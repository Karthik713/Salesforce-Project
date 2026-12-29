/**
 * RFP_RepeatOrderLeadService
 *
 * A customer who already has an Opportunity sends the SAME product with the SAME
 * quantity again. The product is not added to the old Opportunity a second time.
 * Instead this service creates a NEW Lead for the customer (a repeat order) so the
 * sales team can work it as a fresh opportunity:
 *
 *   - Lead: customer details from the RFP Request, Lead Source "RFP", Status "New",
 *           owned by the owner of the existing Opportunity. The Description holds
 *           the repeat products and a link to the existing Opportunity.
 *   - RFP Request: a new request for that Lead (no email thread), so the thread's
 *           own RFP Request and Lead are not touched.
 *   - Product Enquiries: the repeated products, linked to the new Lead / request.
 *           When the Lead is converted, the existing conversion code creates the
 *           new Opportunity with these products.
 *   - Bell notification to the Opportunity owner.
 *
 * Never throws: everything is rolled back to a savepoint on any error, so
 * a failure here cannot break the processing of the email.
 */
public with sharing class RFP_RepeatOrderLeadService {

    private static final String NOTIF_TYPE_DEV_NAME = 'Unmatched_Product_Review';

    @TestVisible private static List<String> sentBodies = new List<String>();

    public class RepeatItem {
        public String rawName;
        public String strength;
        public String packaging;
        public String unitRaw;
        public Decimal quantity;
        public Id productId;
        public Id sourceMessageId;
        // Set when the Product Enquiry already exists (it is moved to the new Lead).
        public Id existingEnquiryId;
    }

    public static Id createRepeatOrderLead(
        Id rfpRequestId,
        Id opportunityId,
        List<RepeatItem> items
    ) {
        if (rfpRequestId == null || items == null || items.isEmpty()) {
            return null;
        }

        Savepoint sp = Database.setSavepoint();

        try {
            return doCreate(rfpRequestId, opportunityId, items);
        } catch (Exception e) {
            Database.rollback(sp);
            System.debug(LoggingLevel.ERROR,
                'RFP_RepeatOrderLeadService failed: ' + e.getMessage()
                + ' | ' + e.getStackTraceString());
            RFP_EmailProcessingQueueable.logFailure('Lead Creation', rfpRequestId,
                'Repeat order Lead was not created: ' + e.getMessage());
            return null;
        }
    }

    private static Id doCreate(
        Id rfpRequestId,
        Id opportunityId,
        List<RepeatItem> items
    ) {
        RFP_Request__c rfp = [
            SELECT Id, Name, OwnerId,
                   Requester_First_Name__c, Requester_Last_Name__c, Requester_Name__c,
                   Requester_Email__c, Requester_Phone__c, Company_Name__c,
                   Source_Mailbox__c, Opportunity__c,
                   Lead__c, Lead__r.FirstName, Lead__r.LastName, Lead__r.Company,
                   Lead__r.Email, Lead__r.Phone, Lead__r.ConvertedOpportunityId
            FROM RFP_Request__c
            WHERE Id = :rfpRequestId
            LIMIT 1
        ];

        Id oppId = opportunityId != null ? opportunityId
            : (rfp.Opportunity__c != null ? rfp.Opportunity__c
                : (rfp.Lead__r != null ? rfp.Lead__r.ConvertedOpportunityId : null));

        if (oppId == null) {
            return null; // no existing Opportunity: not a repeat order
        }

        Opportunity opp = [
            SELECT Id, Name, OwnerId, AccountId, Account.Name
            FROM Opportunity
            WHERE Id = :oppId
            LIMIT 1
        ];

        // ----- Customer details (request first, then the existing Lead) -----
        String firstName = rfp.Requester_First_Name__c;
        String lastName = rfp.Requester_Last_Name__c;

        if (String.isBlank(firstName) && String.isBlank(lastName)
            && !String.isBlank(rfp.Requester_Name__c)) {
            List<String> parts = rfp.Requester_Name__c.trim().split('\\s+');
            if (parts.size() > 1) {
                firstName = parts[0];
                parts.remove(0);
                lastName = String.join(parts, ' ');
            } else {
                lastName = parts[0];
            }
        }
        if (String.isBlank(lastName) && rfp.Lead__r != null) {
            firstName = rfp.Lead__r.FirstName;
            lastName = rfp.Lead__r.LastName;
        }
        if (String.isBlank(lastName) && !String.isBlank(firstName)) {
            lastName = firstName;
            firstName = null;
        }

        String email = !String.isBlank(rfp.Requester_Email__c)
            ? rfp.Requester_Email__c
            : (rfp.Lead__r != null ? rfp.Lead__r.Email : null);

        if (String.isBlank(lastName)) {
            lastName = !String.isBlank(email) ? email.substringBefore('@') : 'Repeat Order';
        }

        String phone = !String.isBlank(rfp.Requester_Phone__c)
            ? rfp.Requester_Phone__c
            : (rfp.Lead__r != null ? rfp.Lead__r.Phone : null);

        // ----- Same customer as the existing Opportunity -----
        // The Convert dialog proposes an existing Account when the Lead's Company
        // equals the Account Name, and an existing Contact when the name matches.
        // So the Lead takes the EXISTING Account name (and the existing Contact's
        // name, found by email), not the company text read from the email.
        String company = null;

        if (opp.AccountId != null) {
            company = opp.Account.Name;

            if (!String.isBlank(email)) {
                for (Contact c : [
                    SELECT FirstName, LastName
                    FROM Contact
                    WHERE AccountId = :opp.AccountId
                    AND Email = :email
                    ORDER BY CreatedDate ASC
                    LIMIT 1
                ]) {
                    firstName = c.FirstName;
                    lastName = c.LastName;
                }
            }
        }
        if (String.isBlank(company)) {
            company = !String.isBlank(rfp.Company_Name__c)
                ? rfp.Company_Name__c
                : (rfp.Lead__r != null ? rfp.Lead__r.Company : null);
        }
        if (String.isBlank(company)) {
            company = lastName;
        }

        // ----- Owner: same as the existing Opportunity (active users only) -----
        Id ownerId = null;
        if (opp.OwnerId != null && opp.OwnerId.getSObjectType() == User.SObjectType) {
            List<User> owners = [SELECT Id FROM User WHERE Id = :opp.OwnerId AND IsActive = true];
            if (!owners.isEmpty()) {
                ownerId = owners[0].Id;
            }
        }

        String oppUrl = URL.getOrgDomainUrl().toExternalForm() + '/' + opp.Id;

        // ----- Lead -----
        Lead newLead = new Lead(
            FirstName = firstName,
            LastName = lastName,
            Email = email,
            Phone = phone,
            Company = company,
            LeadSource = 'RFP',
            Status = 'New',
            Description = buildDescription(rfp, opp, oppUrl, items)
        );
        if (ownerId != null) {
            newLead.OwnerId = ownerId;
        }

        Database.DMLOptions options = new Database.DMLOptions();
        options.DuplicateRuleHeader.allowSave = true; // same customer on purpose
        Database.SaveResult leadResult = Database.insert(newLead, options);
        if (!leadResult.isSuccess()) {
            throw new RepeatLeadException('Lead: ' + leadResult.getErrors()[0].getMessage());
        }

        // ----- RFP Request for the new Lead (no email thread) -----
        RFP_Request__c newRequest = new RFP_Request__c(
            Lead__c = newLead.Id,
            Requester_First_Name__c = firstName,
            Requester_Last_Name__c = lastName,
            Requester_Name__c = rfp.Requester_Name__c,
            Requester_Email__c = email,
            Requester_Phone__c = phone,
            Company_Name__c = rfp.Company_Name__c,
            Source_Mailbox__c = rfp.Source_Mailbox__c
        );
        if (ownerId != null) {
            newRequest.OwnerId = ownerId;
        }
        insert newRequest;

        // ----- Product Enquiries -----
        List<Product_Enquiry__c> toUpdate = new List<Product_Enquiry__c>();
        List<Product_Enquiry__c> toInsert = new List<Product_Enquiry__c>();

        for (RepeatItem item : items) {
            if (item.existingEnquiryId != null) {
                toUpdate.add(new Product_Enquiry__c(
                    Id = item.existingEnquiryId,
                    Lead__c = newLead.Id,
                    RFP_Request__c = newRequest.Id,
                    Opportunity__c = null,
                    Opportunity_Line_Item_Id__c = null
                ));
            } else {
                Product_Enquiry__c pe = new Product_Enquiry__c(
                    RFP_Request__c = newRequest.Id,
                    Lead__c = newLead.Id,
                    Source_Message__c = item.sourceMessageId,
                    Product_Name_Raw__c = item.rawName,
                    Strength__c = item.strength,
                    Packaging__c = item.packaging,
                    Quantity__c = item.quantity,
                    Unit_Raw__c = item.unitRaw,
                    Product__c = item.productId,
                    Match_Status__c = item.productId != null ? 'Matched' : 'Unmatched'
                );
                if (ownerId != null) {
                    pe.OwnerId = ownerId;
                }
                toInsert.add(pe);
            }
        }
        if (!toUpdate.isEmpty()) {
            update toUpdate;
        }
        if (!toInsert.isEmpty()) {
            insert toInsert;
        }

        notifyOwner(ownerId, newLead, company, opp, items);

        // Same acknowledgement as any other new RFP Lead; never throws.
        RFP_CustomerMatchingService.sendLeadAcknowledgements(
            new Set<Id>{ newRequest.Id });

        return newLead.Id;
    }

    private static String buildDescription(
        RFP_Request__c rfp, Opportunity opp, String oppUrl, List<RepeatItem> items
    ) {
        String text = 'REPEAT ORDER - this customer already has the same product(s) with the same '
            + 'quantity on an existing Opportunity.\n\n'
            + 'Existing Opportunity: ' + opp.Name + '\n' + oppUrl + '\n\n'
            + 'Repeat products:\n';
        for (RepeatItem item : items) {
            text += '- ' + line(item) + '\n';
        }
        text += '\nSource RFP Request: ' + rfp.Name;
        return text;
    }

    private static void notifyOwner(
        Id ownerId, Lead newLead, String company, Opportunity opp, List<RepeatItem> items
    ) {
        if (ownerId == null) {
            return;
        }
        try {
            List<CustomNotificationType> types = [
                SELECT Id FROM CustomNotificationType
                WHERE DeveloperName = :NOTIF_TYPE_DEV_NAME LIMIT 1
            ];
            if (types.isEmpty()) {
                return;
            }

            List<String> lines = new List<String>();
            for (RepeatItem item : items) {
                lines.add(RFP_NotificationFormat.fromLabel(line(item)));
            }

            // Same layout as every RFP bell (RFP_NotificationFormat).
            String body = RFP_NotificationFormat.compose(
                new List<String>{
                    RFP_NotificationFormat.field('Customer', company),
                    RFP_NotificationFormat.field('Existing Opportunity', opp.Name)
                },
                new List<RFP_NotificationFormat.Section>{
                    new RFP_NotificationFormat.Section(
                        RFP_NotificationFormat.REQUESTED + ' Products Requested',
                        lines, false)
                },
                'Requested again with the same quantity: a new Lead was created '
                    + 'for this repeat order.',
                null
            );

            if (Test.isRunningTest()) {
                sentBodies.add(body);
            }

            Messaging.CustomNotification n = new Messaging.CustomNotification();
            n.setNotificationTypeId(types[0].Id);
            n.setTitle('\uD83D\uDD01 Repeat Order - New Lead Created');
            n.setBody(body);
            n.setTargetId(newLead.Id);
            n.send(RFP_NotificationRecipients.resolve(
                new Map<Id, Id>{ newLead.Id => ownerId }).get(newLead.Id));
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Repeat order bell failed: ' + e.getMessage());
            RFP_EmailProcessingQueueable.logFailure('Notification', newLead.Id,
                'Repeat order notification failed: ' + e.getMessage());
        }
    }

    private static String line(RepeatItem item) {
        String text = item.rawName == null ? '' : item.rawName;
        if (item.quantity != null) {
            text += ' - ' + item.quantity.stripTrailingZeros().toPlainString();
            if (!String.isBlank(item.unitRaw)) {
                text += ' ' + item.unitRaw;
            }
        }
        return text;
    }

    public class RepeatLeadException extends Exception {}
}