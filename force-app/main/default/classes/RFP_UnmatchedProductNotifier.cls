/**
 * RFP_UnmatchedProductNotifier
 *
 * Tells the Lead Owner that products from an RFP email could not be matched to
 * the catalogue. Sends:
 *   1. A colourful HTML email (one email per owner, all of that owner's unmatched
 *      products in one table with a "Review Product Enquiry" button).
 *   2. A clean bell notification (title + one line per product, no HTML tags).
 *
 * Called from the flow Product_Enquiry_Unmatched through the invocable action
 * "Notify Lead Owner - Unmatched Products". Pass {!$Record.Id}.
 * Never throws: a notification problem must not roll back the Product Enquiry save.
 */
public with sharing class RFP_UnmatchedProductNotifier {

    private static final String NOTIF_TYPE_DEV_NAME = 'Unmatched_Product_Review';

    @InvocableMethod(
        label='Notify Lead Owner - Unmatched Products'
        description='Sends a styled email and a bell notification to the Lead Owner for unmatched Product Enquiries.'
    )
    public static void notifyOwners(List<Id> enquiryIds) {
        try {
            sendNotifications(enquiryIds);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,
                'RFP_UnmatchedProductNotifier failed: ' + e.getMessage()
                + ' | ' + e.getStackTraceString());
        }
    }

    @TestVisible
    private static void sendNotifications(List<Id> enquiryIds) {
        if (enquiryIds == null || enquiryIds.isEmpty()) {
            return;
        }

        List<Product_Enquiry__c> enquiries = [
            SELECT Id, Name, Product_Name_Raw__c, Strength__c, Quantity__c,
                   Unit_Raw__c, Unit__c,
                   RFP_Request__c, RFP_Request__r.Name,
                   Lead__c, Lead__r.Name, Lead__r.Company, Lead__r.OwnerId
            FROM Product_Enquiry__c
            WHERE Id IN :enquiryIds
            AND Lead__c != null
        ];

        // Group by Lead Owner. Only real users get a notification (a queue cannot).
        Map<Id, List<Product_Enquiry__c>> byOwner = new Map<Id, List<Product_Enquiry__c>>();
        for (Product_Enquiry__c pe : enquiries) {
            Id ownerId = pe.Lead__r.OwnerId;
            if (ownerId == null || ownerId.getSObjectType() != User.SObjectType) {
                continue;
            }
            if (!byOwner.containsKey(ownerId)) {
                byOwner.put(ownerId, new List<Product_Enquiry__c>());
            }
            byOwner.get(ownerId).add(pe);
        }
        if (byOwner.isEmpty()) {
            return;
        }

        Map<Id, User> owners = new Map<Id, User>([
            SELECT Id, FirstName, LastName, IsActive
            FROM User
            WHERE Id IN :byOwner.keySet() AND IsActive = true
        ]);

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();
        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

        for (Id ownerId : byOwner.keySet()) {
            User owner = owners.get(ownerId);
            if (owner == null) {
                continue;
            }
            List<Product_Enquiry__c> items = byOwner.get(ownerId);

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setTargetObjectId(ownerId);
            mail.setSaveAsActivity(false);
            mail.setSubject(buildSubject(items));
            mail.setHtmlBody(buildHtml(owner, items, baseUrl));
            mail.setPlainTextBody(buildPlain(owner, items, baseUrl));
            emails.add(mail);

            sendBell(ownerId, items);
        }

        if (!emails.isEmpty()) {
            List<Messaging.SendEmailResult> results = Messaging.sendEmail(emails, false);
            for (Messaging.SendEmailResult r : results) {
                if (!r.isSuccess()) {
                    System.debug(LoggingLevel.WARN,
                        'Unmatched product email failed: ' + r.getErrors()[0].getMessage());
                }
            }
        }
    }

    // ---------- Bell ----------

    private static void sendBell(Id ownerId, List<Product_Enquiry__c> items) {
        try {
            List<CustomNotificationType> types = [
                SELECT Id FROM CustomNotificationType
                WHERE DeveloperName = :NOTIF_TYPE_DEV_NAME LIMIT 1
            ];
            if (types.isEmpty()) {
                return;
            }
            Product_Enquiry__c first = items[0];
            Integer count = items.size();

            List<String> lines = new List<String>();
            for (Product_Enquiry__c pe : items) {
                lines.add(RFP_NotificationFormat.product(
                    pe.Product_Name_Raw__c, pe.Strength__c, pe.Quantity__c,
                    String.isBlank(pe.Unit_Raw__c) ? pe.Unit__c : pe.Unit_Raw__c));
            }

            // Same layout as every RFP bell (RFP_NotificationFormat).
            String body = RFP_NotificationFormat.compose(
                new List<String>{
                    RFP_NotificationFormat.field('Customer', first.Lead__r.Name),
                    RFP_NotificationFormat.field('RFP Request',
                        first.RFP_Request__r == null
                            ? null : first.RFP_Request__r.Name)
                },
                new List<RFP_NotificationFormat.Section>{
                    new RFP_NotificationFormat.Section(
                        RFP_NotificationFormat.UNMATCHED +
                            (count == 1 ? ' Unmatched Product' : ' Unmatched Products'),
                        lines, false)
                },
                'Please review the product enquiry.',
                null
            );

            Messaging.CustomNotification n = new Messaging.CustomNotification();
            n.setNotificationTypeId(types[0].Id);
            n.setTitle(RFP_NotificationFormat.BELL + ' Action Required \u2013 '
                + (count == 1 ? 'Unmatched Product' : count + ' Unmatched Products'));
            n.setBody(body);
            n.setTargetId(first.Id);
            // Current Lead owner plus the designated administrators, each once.
            n.send(RFP_NotificationRecipients.resolve(
                new Map<Id, Id>{ first.Id => ownerId }).get(first.Id));
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Unmatched product bell failed: ' + e.getMessage());
        }
    }

    // ---------- Email ----------

    private static String buildSubject(List<Product_Enquiry__c> items) {
        String lead = items[0].Lead__r.Company != null ? items[0].Lead__r.Company : items[0].Lead__r.Name;
        return (items.size() == 1
            ? 'Action needed: 1 unmatched product'
            : 'Action needed: ' + items.size() + ' unmatched products')
            + ' - ' + safe(lead);
    }

    private static String buildHtml(User owner, List<Product_Enquiry__c> items, String baseUrl) {
        Product_Enquiry__c first = items[0];
        String who = first.Lead__r.Company != null ? first.Lead__r.Company : first.Lead__r.Name;
        String rfpName = first.RFP_Request__r != null ? first.RFP_Request__r.Name : '';
        String reviewUrl = baseUrl + '/' + first.Id;

        String rows = '';
        Integer i = 0;
        for (Product_Enquiry__c pe : items) {
            String bg = Math.mod(i, 2) == 0 ? '#ffffff' : '#f8fafc';
            rows += '<tr style="background:' + bg + ';">'
                + '<td style="padding:12px 16px;border-bottom:1px solid #e5e7eb;font-size:14px;color:#111827;">'
                + '<a href="' + baseUrl + '/' + pe.Id + '" style="color:#0b5cab;text-decoration:none;font-weight:600;">'
                + esc(pe.Product_Name_Raw__c) + '</a>'
                + '<div style="font-size:11px;color:#6b7280;margin-top:2px;">' + esc(pe.Name) + '</div></td>'
                + '<td align="right" style="padding:12px 16px;border-bottom:1px solid #e5e7eb;font-size:14px;'
                + 'color:#111827;font-weight:700;">' + esc(qty(pe.Quantity__c)) + '</td>'
                + '<td align="center" style="padding:12px 16px;border-bottom:1px solid #e5e7eb;">'
                + '<span style="background:#fee2e2;color:#b91c1c;font-size:11px;font-weight:700;'
                + 'padding:4px 10px;border-radius:12px;">NOT IN CATALOGUE</span></td></tr>';
            i++;
        }

        String html =
            '<div style="background:#f1f5f9;padding:24px 0;font-family:Segoe UI,Arial,sans-serif;">'
            + '<table align="center" width="620" cellpadding="0" cellspacing="0" '
            + 'style="width:620px;max-width:100%;background:#ffffff;border-radius:12px;overflow:hidden;'
            + 'box-shadow:0 2px 8px rgba(15,23,42,0.12);">'
            // Header
            + '<tr><td style="background:linear-gradient(135deg,#f97316,#dc2626);padding:28px 32px;">'
            + '<div style="font-size:12px;letter-spacing:2px;color:#ffedd5;font-weight:700;">PRODUCT REVIEW REQUIRED</div>'
            + '<div style="font-size:24px;color:#ffffff;font-weight:700;margin-top:6px;">'
            + '&#9888;&#65039; ' + (items.size() == 1 ? 'Unmatched product' : items.size() + ' unmatched products')
            + '</div></td></tr>'
            // Greeting
            + '<tr><td style="padding:28px 32px 8px 32px;font-size:15px;color:#374151;line-height:1.6;">'
            + 'Hi ' + esc(owner.FirstName != null ? owner.FirstName : owner.LastName) + ',<br/><br/>'
            + (items.size() == 1 ? 'A product' : 'Products') + ' requested by <b>' + esc(who) + '</b>'
            + (String.isNotBlank(rfpName) ? ' (' + esc(rfpName) + ')' : '')
            + ' could not be matched to the product catalogue.</td></tr>'
            // Table
            + '<tr><td style="padding:16px 32px;"><table width="100%" cellpadding="0" cellspacing="0" '
            + 'style="border:1px solid #e5e7eb;border-radius:8px;border-collapse:separate;overflow:hidden;">'
            + '<tr style="background:#1e293b;">'
            + '<th align="left" style="padding:12px 16px;font-size:12px;color:#ffffff;letter-spacing:1px;">PRODUCT</th>'
            + '<th align="right" style="padding:12px 16px;font-size:12px;color:#ffffff;letter-spacing:1px;">QUANTITY</th>'
            + '<th align="center" style="padding:12px 16px;font-size:12px;color:#ffffff;letter-spacing:1px;">STATUS</th></tr>'
            + rows + '</table></td></tr>'
            // Next steps
            + '<tr><td style="padding:8px 32px 8px 32px;"><div style="background:#fffbeb;border-left:4px solid #f59e0b;'
            + 'padding:14px 18px;border-radius:6px;font-size:14px;color:#78350f;line-height:1.6;">'
            + '<b>What to do</b><br/>'
            + '1. Open the Product Enquiry and select the correct catalogue Product.<br/>'
            + '2. Set <b>Unmatched Status</b> to <b>Resolved</b>, or to <b>Rejected</b> if it is not a real product.'
            + '</div></td></tr>'
            // Button
            + '<tr><td align="center" style="padding:24px 32px 32px 32px;">'
            + '<a href="' + reviewUrl + '" style="background:#0b5cab;color:#ffffff;text-decoration:none;'
            + 'font-size:15px;font-weight:700;padding:14px 36px;border-radius:8px;display:inline-block;">'
            + 'Review Product Enquiry</a></td></tr>'
            // Footer
            + '<tr><td style="background:#f8fafc;padding:16px 32px;font-size:12px;color:#6b7280;text-align:center;">'
            + 'Sent automatically by RFP Automation</td></tr>'
            + '</table></div>';
        return html;
    }

    private static String buildPlain(User owner, List<Product_Enquiry__c> items, String baseUrl) {
        String text = 'Hi ' + (owner.FirstName != null ? owner.FirstName : owner.LastName) + ',\n\n'
            + 'These products could not be matched to the catalogue:\n\n';
        for (Product_Enquiry__c pe : items) {
            text += '- ' + safe(pe.Product_Name_Raw__c) + ' | Qty: ' + qty(pe.Quantity__c)
                + ' | ' + baseUrl + '/' + pe.Id + '\n';
        }
        text += '\nSelect the correct Product and set Unmatched Status to Resolved or Rejected.';
        return text;
    }

    // ---------- Helpers ----------

    private static String esc(String s) {
        return s == null ? '' : s.escapeHtml4();
    }

    private static String safe(String s) {
        return s == null ? '' : s;
    }

    private static String qty(Decimal q) {
        if (q == null) {
            return '-';
        }
        return q.stripTrailingZeros().toPlainString();
    }
}