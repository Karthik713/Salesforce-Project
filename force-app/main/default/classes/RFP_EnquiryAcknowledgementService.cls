/**
 * Class Name : RFP_EnquiryAcknowledgementService
 *
 * 18-Dec-2026: the email is now a colourful HTML template (plain-text fallback)
 * titled "Opportunity Created" or "Opportunity Updated" and lists the product
 * names with quantities. Sending rules below are unchanged.
 *
 * 18-Dec-2026 (later): messages of the SAME RFP Request that become complete in
 * one transaction (for example at Lead conversion, when the whole thread is
 * added to the new Opportunity) are combined into ONE email. Each message still
 * gets its own Success / Skipped event, so none of them is ever sent twice.
 *
 * Sends ONE email to the existing Contact for an incoming email message, but
 * only when every Product Enquiry of that message is resolved:
 *    - ADDED   : it now has an Opportunity Product, or
 *    - REJECTED: Product Review Status = Gap Rejected (or its Product Gap is
 *                Rejected).
 * While any Product Enquiry of the message is still pending (for example
 * Unmatched and waiting for review) nothing is sent. The same check runs again
 * whenever an enquiry is added to the Opportunity or rejected, so the email
 * goes out as soon as the last pending enquiry is resolved.
 *
 * The email says:
 *    - Accepted Products (added to the Opportunity, with the matched product
 *      name when it differs),
 *    - Rejected Products, and
 *    - a short summary with the counts.
 *
 * Rules
 *    - Only the enquiries of the current email message are listed.
 *    - If the Opportunity is closed (or missing) no email is sent and nothing
 *      about the closed Opportunity is mentioned.
 *    - One email per email message. A Success or Skipped event in
 *      RFP_Processing_Event__c (Stage = Notification, Correlation Id =
 *      ACK-<email message Id>) blocks any repeat, including retries.
 *    - A missing or invalid Contact email is skipped and logged.
 *    - Sent from Apex as an outbound email: it is not an inbound message, so it
 *      cannot start another RFP processing cycle.
 *    - No prices, availability or other commercial commitments.
 *    - Callers wrap the call in try/catch: a failure here never stops RFP
 *      processing.
 */
public class RFP_EnquiryAcknowledgementService {

    // Sign-off. Change these two lines if the wording must differ.
    @TestVisible private static final String SIGN_OFF_TEAM = 'Business Development Team';
    @TestVisible private static final String SIGN_OFF_COMPANY = 'API RFP';

    private static final String EVENT_STAGE = 'Notification';
    private static final String REVIEW_REJECTED = 'Gap Rejected';
    private static final String GAP_REJECTED = 'Rejected';
    private static final String UNMATCHED_REJECTED = 'Rejected';
    private static final String EN_DASH = '\u2013';

    private static final Pattern EMAIL_PATTERN = Pattern.compile(
        '^[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$'
    );

    // Guards against a second send in the same transaction.
    private static Set<String> sentInTransaction = new Set<String>();

    // Used by RFP_CustomerMatchingService (key = RFP Request Id,
    // value = the Email Message being processed).
    public static void sendAcknowledgements(
        Map<Id, Id> messageIdByRequestId
    ) {

        if (messageIdByRequestId == null ||
            messageIdByRequestId.isEmpty()) {
            return;
        }

        sendForMessages(new Set<Id>(messageIdByRequestId.values()));
    }

    // Checks each Email Message and sends its email when every Product
    // Enquiry of it is added or rejected.
    public static void sendForMessages(Set<Id> messageIds) {

        if (messageIds == null || messageIds.isEmpty()) {
            return;
        }

        // 1. Skip messages that were already handled (retry, reprocessing).

        Set<String> correlationIds = new Set<String>();

        for (Id messageId : messageIds) {
            correlationIds.add(correlationId(messageId));
        }

        Set<String> alreadyHandled = new Set<String>();

        for (RFP_Processing_Event__c existing : [
            SELECT Correlation_Id__c
            FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c IN :correlationIds
            AND Stage__c = :EVENT_STAGE
            AND Status__c IN ('Success', 'Skipped')
        ]) {
            alreadyHandled.add(existing.Correlation_Id__c);
        }

        Set<Id> pendingMessageIds = new Set<Id>();

        for (Id messageId : messageIds) {

            String corrId = correlationId(messageId);

            if (!alreadyHandled.contains(corrId) &&
                !sentInTransaction.contains(corrId)) {

                pendingMessageIds.add(messageId);
            }
        }

        if (pendingMessageIds.isEmpty()) {
            return;
        }

        // 2. Product Enquiries of these messages (duplicates merged into
        //    another enquiry are ignored).

        Map<Id, List<Product_Enquiry__c>> enquiriesByMessage =
            new Map<Id, List<Product_Enquiry__c>>();

        Set<Id> requestIds = new Set<Id>();
        Set<Id> lineItemIds = new Set<Id>();

        for (Product_Enquiry__c pe : [
            SELECT Id,
                   Name,
                   RFP_Request__c,
                   Source_Message__c,
                   Source_Message__r.Message_Id__c,
                   Product_Name_Raw__c,
                   Product__c,
                   Match_Status__c,
                   Opportunity__c,
                   Opportunity__r.IsClosed,
                   Opportunity_Line_Item_Id__c,
                   Unmatched_Status__c,
                   Quantity__c,
                   Unit__c
            FROM Product_Enquiry__c
            WHERE Source_Message__c IN :pendingMessageIds
            AND Merged_Into__c = null
            ORDER BY CreatedDate ASC, Id ASC
        ]) {

            if (!enquiriesByMessage.containsKey(pe.Source_Message__c)) {
                enquiriesByMessage.put(
                    pe.Source_Message__c,
                    new List<Product_Enquiry__c>()
                );
            }

            enquiriesByMessage.get(pe.Source_Message__c).add(pe);

            if (pe.RFP_Request__c != null) {
                requestIds.add(pe.RFP_Request__c);
            }

            Id lineItemId = toId(pe.Opportunity_Line_Item_Id__c);

            if (lineItemId != null) {
                lineItemIds.add(lineItemId);
            }
        }

        // Nothing to send while every message still has an open enquiry.
        for (Id messageId : new List<Id>(enquiriesByMessage.keySet())) {
            for (Product_Enquiry__c pe : enquiriesByMessage.get(messageId)) {
                if (toId(pe.Opportunity_Line_Item_Id__c) == null &&
                    !isRejected(pe)) {
                    enquiriesByMessage.remove(messageId);
                    break;
                }
            }
        }

        if (enquiriesByMessage.isEmpty()) {
            return;
        }

        Map<Id, RFP_Request__c> requests =
            new Map<Id, RFP_Request__c>([
                SELECT Id,
                       Name,
                       Contact__c,
                       Contact__r.Name,
                       Contact__r.Email,
                       Opportunity__c,
                       Opportunity__r.Name,
                       Opportunity__r.IsClosed
                FROM RFP_Request__c
                WHERE Id IN :requestIds
            ]);

        // All Opportunity Products of the involved Opportunities. Used to tell
        // "Opportunity created" (this message created every product on it) from
        // "Opportunity updated" (it already had products from earlier emails).
        Set<Id> involvedOpportunityIds = new Set<Id>();

        for (RFP_Request__c r : requests.values()) {
            if (r.Opportunity__c != null) {
                involvedOpportunityIds.add(r.Opportunity__c);
            }
        }

        Map<Id, Set<Id>> linesByOpportunity = new Map<Id, Set<Id>>();

        if (!involvedOpportunityIds.isEmpty()) {

            for (OpportunityLineItem oli : [
                SELECT Id, OpportunityId
                FROM OpportunityLineItem
                WHERE OpportunityId IN :involvedOpportunityIds
            ]) {

                if (!linesByOpportunity.containsKey(oli.OpportunityId)) {
                    linesByOpportunity.put(oli.OpportunityId, new Set<Id>());
                }

                linesByOpportunity.get(oli.OpportunityId).add(oli.Id);
            }
        }

        // Opportunity Product names (the product that was really added).

        Map<Id, String> lineItemNames = new Map<Id, String>();

        if (!lineItemIds.isEmpty()) {

            for (OpportunityLineItem oli : [
                SELECT Id, Product2.Name
                FROM OpportunityLineItem
                WHERE Id IN :lineItemIds
            ]) {
                lineItemNames.put(oli.Id, oli.Product2.Name);
            }
        }

        Set<String> ownMailboxes = getOwnAddresses();
        Id orgWideId = getOrgWideEmailId();

        // One email per RFP Request. When several email messages of the same
        // RFP Request become complete in one transaction (for example when the
        // Lead is converted and the whole thread is added to the new
        // Opportunity) their products are combined into ONE email. Each message
        // still gets its own Success / Skipped event, so none is sent twice.
        Map<Id, ReadyBundle> bundles = new Map<Id, ReadyBundle>();
        List<RFP_Processing_Event__c> events =
            new List<RFP_Processing_Event__c>();

        // 3. Decide per message.

        for (Id messageId : enquiriesByMessage.keySet()) {

            List<Product_Enquiry__c> enquiries =
                enquiriesByMessage.get(messageId);

            String corrId = correlationId(messageId);

            // All enquiries of the message must be added or rejected.

            List<EnquiryLine> addedLines = new List<EnquiryLine>();
            List<EnquiryLine> rejectedLines = new List<EnquiryLine>();
            Set<Id> messageLineIds = new Set<Id>();
            Boolean allResolved = true;
            Boolean anyAddedOnClosedOpportunity = false;

            for (Product_Enquiry__c pe : enquiries) {

                Id lineItemId = toId(pe.Opportunity_Line_Item_Id__c);

                if (lineItemId != null) {

                    if (pe.Opportunity__r != null &&
                        pe.Opportunity__r.IsClosed) {
                        anyAddedOnClosedOpportunity = true;
                    }

                    messageLineIds.add(lineItemId);
                    addedLines.add(addedLine(pe, lineItemNames.get(lineItemId)));

                } else if (isRejected(pe)) {

                    rejectedLines.add(rejectedLine(pe));

                } else {

                    allResolved = false;
                    break;
                }
            }

            // Still pending: wait. The check runs again when it is resolved.
            if (!allResolved) {
                continue;
            }

            RFP_Request__c rfp = requests.get(enquiries[0].RFP_Request__c);

            if (rfp == null || rfp.Contact__c == null) {
                continue;
            }

            // Closed (or no) Opportunity: no email, and nothing about the
            // closed Opportunity's products is sent.
            if (anyAddedOnClosedOpportunity ||
                rfp.Opportunity__c == null ||
                rfp.Opportunity__r == null ||
                rfp.Opportunity__r.IsClosed) {

                System.debug(
                    'RFP acknowledgement not sent for ' + rfp.Name +
                    ': the Opportunity is closed or missing.'
                );
                continue;
            }

            String toAddress = rfp.Contact__r.Email;

            if (String.isBlank(toAddress) ||
                !EMAIL_PATTERN.matcher(toAddress.trim()).matches()) {

                events.add(buildEvent(
                    corrId, rfp.Id, 'Skipped',
                    'Email not sent: Contact email is missing or invalid.'
                ));
                continue;
            }

            toAddress = toAddress.trim();

            // Never mail our own mailboxes (avoids a mail loop).
            if (ownMailboxes.contains(toAddress.toLowerCase())) {

                events.add(buildEvent(
                    corrId, rfp.Id, 'Skipped',
                    'Email not sent: recipient is an RFP mailbox address.'
                ));
                continue;
            }

            ReadyBundle bundle = bundles.get(rfp.Id);

            if (bundle == null) {
                bundle = new ReadyBundle();
                bundle.rfp = rfp;
                bundle.toAddress = toAddress;
                bundles.put(rfp.Id, bundle);
            }

            bundle.addedLines.addAll(addedLines);
            bundle.rejectedLines.addAll(rejectedLines);
            bundle.lineIds.addAll(messageLineIds);
            bundle.correlationIds.add(corrId);

            String customerMessageId =
                enquiries[0].Source_Message__r.Message_Id__c;
            if (!String.isBlank(customerMessageId)) {
                bundle.customerMessageIds.add(customerMessageId);
            }
        }

        // 4. Build one email per bundle.

        List<Messaging.SingleEmailMessage> emails =
            new List<Messaging.SingleEmailMessage>();
        List<ReadyBundle> sendBundles = new List<ReadyBundle>();

        for (ReadyBundle bundle : bundles.values()) {

            RFP_Request__c rfp = bundle.rfp;

            Messaging.SingleEmailMessage email =
                new Messaging.SingleEmailMessage();

            email.setTargetObjectId(rfp.Contact__c);
            email.setWhatId(rfp.Id);
            email.setSaveAsActivity(true);

            // "Updated" when the Opportunity already held products that this
            // email did not add; otherwise it was created by this email.
            Boolean opportunityUpdated = false;
            Set<Id> opportunityLines =
                linesByOpportunity.get(rfp.Opportunity__c);

            if (opportunityLines != null) {
                for (Id existingLineId : opportunityLines) {
                    if (!bundle.lineIds.contains(existingLineId)) {
                        opportunityUpdated = true;
                        break;
                    }
                }
            }

            email.setSubject(
                'Product Enquiry Update ' + EN_DASH + ' Opportunity ' +
                (opportunityUpdated ? 'Updated' : 'Created')
            );
            email.setHtmlBody(buildHtml(
                rfp, bundle.addedLines, bundle.rejectedLines, opportunityUpdated
            ));
            email.setPlainTextBody(buildBody(
                rfp, bundle.addedLines, bundle.rejectedLines, opportunityUpdated
            ));

            if (orgWideId != null) {
                email.setOrgWideEmailAddressId(orgWideId);
            }

            // Sent as a reply, so the customer's answer returns to its thread.
            if (!bundle.customerMessageIds.isEmpty()) {
                email.setInReplyTo(bundle.customerMessageIds[
                    bundle.customerMessageIds.size() - 1]);
                email.setReferences(
                    String.join(bundle.customerMessageIds, ' '));
            }

            emails.add(email);
            sendBundles.add(bundle);

            for (String corrId : bundle.correlationIds) {
                sentInTransaction.add(corrId);
            }
        }

        // 5. Send, and keep the Success events only where the send worked.

        if (!emails.isEmpty()) {

            List<Messaging.SendEmailResult> sendResults =
                Messaging.sendEmail(emails, false);

            for (Integer i = 0; i < sendBundles.size(); i++) {

                ReadyBundle bundle = sendBundles[i];
                Boolean sent = sendResults[i].isSuccess();

                for (String corrId : bundle.correlationIds) {

                    if (sent) {

                        events.add(buildEvent(
                            corrId, bundle.rfp.Id, 'Success',
                            'Email sent to ' + bundle.toAddress + ': ' +
                            bundle.addedLines.size() +
                            ' added to the Opportunity, ' +
                            bundle.rejectedLines.size() + ' rejected.'
                        ));

                    } else {

                        // Not marked handled, so a retry can still send it.
                        sentInTransaction.remove(corrId);

                        events.add(buildEvent(
                            corrId, bundle.rfp.Id, 'Failed',
                            'Email failed: ' +
                            sendResults[i].getErrors()[0].getMessage()
                        ));
                    }
                }
            }
        }

        if (!events.isEmpty()) {
            Database.insert(events, false);
        }
    }

    // Products of one RFP Request that are ready for one combined email.
    private class ReadyBundle {
        public RFP_Request__c rfp;
        public String toAddress;
        public List<EnquiryLine> addedLines = new List<EnquiryLine>();
        public List<EnquiryLine> rejectedLines = new List<EnquiryLine>();
        public Set<Id> lineIds = new Set<Id>();
        public List<String> correlationIds = new List<String>();
        public List<String> customerMessageIds = new List<String>();
    }

    // =============================================
    // EMAIL BODY
    // =============================================

    // One product line of the email.
    private class EnquiryLine {
        public String requested;   // name the customer asked for
        public String matched;     // catalogue product when it differs, else null
        public String quantity;    // "200 kg", or blank

        public String toText() {
            String text = requested;

            if (!String.isBlank(quantity)) {
                text += ' ' + EN_DASH + ' ' + quantity;
            }

            if (!String.isBlank(matched)) {
                text += ' (Matched Product: ' + matched + ')';
            }

            return text;
        }
    }

    // Plain-text version (fallback for mail clients without HTML).
    private static String buildBody(
        RFP_Request__c rfp,
        List<EnquiryLine> addedLines,
        List<EnquiryLine> rejectedLines,
        Boolean opportunityUpdated
    ) {

        String customerName = String.isBlank(rfp.Contact__r.Name)
            ? 'Customer'
            : rfp.Contact__r.Name;

        Integer accepted = addedLines.size();
        Integer rejected = rejectedLines.size();

        String body = 'Dear ' + customerName + ',\n\n' +
            'Thank you for sharing your product requirements with ' +
            SIGN_OFF_COMPANY + '.\n\n' +
            'Your Opportunity "' + rfp.Opportunity__r.Name + '" has been ' +
            (opportunityUpdated ? 'updated' : 'created') + '.\n\n';

        if (accepted > 0) {

            body += 'Accepted Products\n' +
                'The following products have been added to the ' +
                'Opportunity:\n\n' +
                numbered(addedLines) + '\n';
        }

        if (rejected > 0) {

            body += 'Rejected Products\n' +
                'Unfortunately, we are unable to proceed with the ' +
                'following requested products:\n\n' +
                numbered(rejectedLines) + '\n';
        }

        body += 'Product Enquiry Summary\n' +
            '* Total Product Enquiries: ' + (accepted + rejected) + '\n' +
            '* Accepted Products: ' + accepted + '\n' +
            '* Rejected Products: ' + rejected + '\n\n' +
            'Our ' + SIGN_OFF_TEAM + ' will contact you regarding the ' +
            'next steps for the accepted products.\n\n' +
            'Thank you for your continued interest in ' +
            SIGN_OFF_COMPANY + '.\n\n' +
            'Thanks and Regards,\n' +
            SIGN_OFF_TEAM + '\n' +
            SIGN_OFF_COMPANY;

        return body;
    }

    // =============================================
    // HTML EMAIL (colourful template)
    // Inline CSS and tables only: works in Outlook, Gmail and mobile clients.
    // =============================================

    private static String buildHtml(
        RFP_Request__c rfp,
        List<EnquiryLine> addedLines,
        List<EnquiryLine> rejectedLines,
        Boolean opportunityUpdated
    ) {

        String customerName = String.isBlank(rfp.Contact__r.Name)
            ? 'Customer'
            : rfp.Contact__r.Name;

        String statusWord = opportunityUpdated ? 'Updated' : 'Created';
        String headerColor = opportunityUpdated ? '#6a11cb' : '#1b6ef3';

        Integer accepted = addedLines.size();
        Integer rejected = rejectedLines.size();

        String html =
            '<div style="margin:0;padding:24px 0;background:#f2f5fa;' +
            'font-family:Segoe UI,Arial,Helvetica,sans-serif;">' +
            '<table role="presentation" width="100%" cellpadding="0" ' +
            'cellspacing="0" style="max-width:640px;margin:0 auto;' +
            'background:#ffffff;border-radius:10px;overflow:hidden;' +
            'border:1px solid #dde3ee;">' +

            // Header
            '<tr><td style="background:' + headerColor + ';' +
            'background:linear-gradient(135deg,' + headerColor + ',#00b4d8);' +
            'padding:28px 30px;color:#ffffff;">' +
            '<div style="font-size:13px;letter-spacing:1px;' +
            'text-transform:uppercase;opacity:0.9;">' +
            esc(SIGN_OFF_COMPANY) + '</div>' +
            '<div style="font-size:24px;font-weight:700;margin-top:6px;">' +
            'Opportunity ' + statusWord + '</div>' +
            '<div style="font-size:14px;margin-top:6px;opacity:0.95;">' +
            esc(rfp.Opportunity__r.Name) + '</div>' +
            '</td></tr>' +

            // Greeting
            '<tr><td style="padding:26px 30px 8px 30px;color:#2b3445;' +
            'font-size:15px;line-height:1.6;">' +
            'Dear ' + esc(customerName) + ',<br/><br/>' +
            'Thank you for sharing your product requirements with ' +
            esc(SIGN_OFF_COMPANY) + '. Here is the latest status of your ' +
            'enquiry.</td></tr>' +

            // Summary chips
            '<tr><td style="padding:10px 30px 4px 30px;">' +
            '<table role="presentation" width="100%" cellpadding="0" ' +
            'cellspacing="0"><tr>' +
            chip('Total', String.valueOf(accepted + rejected), '#eef2ff', '#3b4cca') +
            chip('Accepted', String.valueOf(accepted), '#e6f7ee', '#1e9e57') +
            chip('Rejected', String.valueOf(rejected), '#fdecec', '#d64545') +
            '</tr></table></td></tr>';

        if (accepted > 0) {
            html += section(
                'Accepted Products',
                'Added to your Opportunity',
                addedLines,
                '#1e9e57', '#e6f7ee', '#c8ecd7'
            );
        }

        if (rejected > 0) {
            html += section(
                'Rejected Products',
                'We are unable to proceed with these products',
                rejectedLines,
                '#d64545', '#fdecec', '#f6cccc'
            );
        }

        html +=
            // Next steps
            '<tr><td style="padding:14px 30px 26px 30px;color:#2b3445;' +
            'font-size:15px;line-height:1.6;">' +
            'Our ' + esc(SIGN_OFF_TEAM) + ' will contact you regarding the ' +
            'next steps for the accepted products.<br/><br/>' +
            'Thanks and Regards,<br/>' +
            '<strong>' + esc(SIGN_OFF_TEAM) + '</strong><br/>' +
            esc(SIGN_OFF_COMPANY) + '</td></tr>' +

            // Footer
            '<tr><td style="background:#f7f9fc;padding:14px 30px;' +
            'color:#7a8599;font-size:12px;text-align:center;">' +
            'This is an automated update about your product enquiry.' +
            '</td></tr>' +

            '</table></div>';

        return html;
    }

    private static String chip(
        String label,
        String value,
        String background,
        String color
    ) {

        return '<td width="33%" style="padding:4px;">' +
            '<div style="background:' + background + ';border-radius:8px;' +
            'text-align:center;padding:12px 4px;">' +
            '<div style="font-size:24px;font-weight:700;color:' + color +
            ';">' + value + '</div>' +
            '<div style="font-size:12px;color:' + color + ';' +
            'text-transform:uppercase;letter-spacing:0.5px;">' +
            label + '</div></div></td>';
    }

    private static String section(
        String title,
        String subtitle,
        List<EnquiryLine> lines,
        String accent,
        String background,
        String border
    ) {

        String html =
            '<tr><td style="padding:16px 30px 0 30px;">' +
            '<div style="border-left:5px solid ' + accent + ';' +
            'padding-left:12px;margin-bottom:10px;">' +
            '<div style="font-size:17px;font-weight:700;color:' + accent +
            ';">' + esc(title) + '</div>' +
            '<div style="font-size:13px;color:#6b7690;">' + esc(subtitle) +
            '</div></div>' +
            '<table role="presentation" width="100%" cellpadding="0" ' +
            'cellspacing="0" style="border-collapse:separate;' +
            'border-spacing:0 6px;">' +
            '<tr>' +
            '<td style="font-size:12px;color:#6b7690;padding:0 12px;">' +
            'PRODUCT</td>' +
            '<td align="right" style="font-size:12px;color:#6b7690;' +
            'padding:0 12px;">QUANTITY</td></tr>';

        for (EnquiryLine line : lines) {

            html += '<tr>' +
                '<td style="background:' + background + ';border:1px solid ' +
                border + ';border-right:none;border-radius:8px 0 0 8px;' +
                'padding:11px 12px;font-size:15px;color:#1f2a3d;">' +
                '<strong>' + esc(line.requested) + '</strong>';

            if (!String.isBlank(line.matched)) {
                html += '<div style="font-size:12px;color:#5b6678;' +
                    'margin-top:2px;">Matched product: ' +
                    esc(line.matched) + '</div>';
            }

            html += '</td>' +
                '<td align="right" style="background:' + background +
                ';border:1px solid ' + border + ';border-left:none;' +
                'border-radius:0 8px 8px 0;padding:11px 12px;' +
                'font-size:15px;font-weight:700;color:' + accent +
                ';white-space:nowrap;">' +
                (String.isBlank(line.quantity) ? '-' : esc(line.quantity)) +
                '</td></tr>';
        }

        html += '</table></td></tr>';

        return html;
    }

    private static String esc(String value) {
        return String.isBlank(value) ? '' : value.escapeHtml4();
    }

    // "Ticagrelor 90 mg - 200 kg (Matched Product: Zynovex 250 mg)"
    private static EnquiryLine addedLine(
        Product_Enquiry__c pe,
        String opportunityProductName
    ) {

        String requested = productLabel(pe);

        EnquiryLine line = new EnquiryLine();
        line.requested = requested;
        line.quantity = quantityText(pe);

        if (!String.isBlank(opportunityProductName) &&
            normalize(opportunityProductName) != normalize(requested)) {

            line.matched = opportunityProductName;
        }

        return line;
    }

    private static EnquiryLine rejectedLine(Product_Enquiry__c pe) {

        EnquiryLine line = new EnquiryLine();
        line.requested = productLabel(pe);
        line.quantity = quantityText(pe);

        return line;
    }

    // Rejected = the Lead Owner set Unmatched Status = Rejected.
    // (The Product Gap based check is disabled together with the Gap logic.)
    private static Boolean isRejected(Product_Enquiry__c pe) {

        return pe.Unmatched_Status__c == UNMATCHED_REJECTED;
        // DISABLED: pe.Product_Review_Status__c == REVIEW_REJECTED ||
        //           (pe.Product_Gap__r != null && pe.Product_Gap__r.Status__c == GAP_REJECTED)
    }

    private static String numbered(List<EnquiryLine> lines) {

        String result = '';

        for (Integer i = 0; i < lines.size(); i++) {
            result += (i + 1) + '. ' + lines[i].toText() + '\n';
        }

        return result;
    }

    private static String productLabel(Product_Enquiry__c pe) {

        return String.isBlank(pe.Product_Name_Raw__c)
            ? pe.Name
            : pe.Product_Name_Raw__c;
    }

    // "200 kg" (unit lower-cased), or blank when no quantity was given.
    private static String quantityText(Product_Enquiry__c pe) {

        if (pe.Quantity__c == null) {
            return '';
        }

        String result = pe.Quantity__c.stripTrailingZeros().toPlainString();

        if (!String.isBlank(pe.Unit__c)) {
            result += ' ' + pe.Unit__c.toLowerCase();
        }

        return result;
    }

    private static String normalize(String value) {
        return String.isBlank(value)
            ? ''
            : value.toLowerCase().replaceAll('[^a-z0-9]', '');
    }

    private static Id toId(String value) {

        if (String.isBlank(value)) {
            return null;
        }

        try {
            return Id.valueOf(value.trim());
        } catch (Exception e) {
            return null;
        }
    }

    private static String correlationId(Id messageId) {
        return 'ACK-' + String.valueOf(messageId);
    }

    private static RFP_Processing_Event__c buildEvent(
        String corrId,
        Id requestId,
        String status,
        String message
    ) {

        return new RFP_Processing_Event__c(
            Correlation_Id__c = corrId,
            Stage__c = EVENT_STAGE,
            Status__c = status,
            Related_Record_Id__c = String.valueOf(requestId),
            Message__c = message,
            Started_At__c = System.now(),
            Attempt__c = 1
        );
    }

    private static List<OrgWideEmailAddress> orgWideAddresses;

    private static List<OrgWideEmailAddress> getOrgWideAddresses() {
        if (orgWideAddresses == null) {
            orgWideAddresses = [
                SELECT Id, Address FROM OrgWideEmailAddress
                ORDER BY CreatedDate ASC
            ];
        }
        return orgWideAddresses;
    }

    // Addresses of this org's own sending/receiving mailboxes.
    private static Set<String> getOwnAddresses() {

        Set<String> addresses = new Set<String>();

        for (OrgWideEmailAddress owa : getOrgWideAddresses()) {
            if (!String.isBlank(owa.Address)) {
                addresses.add(owa.Address.toLowerCase());
            }
        }

        return addresses;
    }

    private static Id getOrgWideEmailId() {

        List<OrgWideEmailAddress> addresses = getOrgWideAddresses();

        return addresses.isEmpty() ? null : addresses[0].Id;
    }
}