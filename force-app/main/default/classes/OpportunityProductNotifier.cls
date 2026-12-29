/**
 * OpportunityProductNotifier
 *
 * Sends the Opportunity Owner ONE bell notification each time products are added
 * to their Opportunity (any source: UI, Flow, API, Apex). All products added in
 * the same transaction to the same Opportunity are listed in a single
 * notification with product name and quantity.
 *
 * Products added by the RFP automation are skipped here because
 * RFP_OpportunityProductHandler already sends its own (richer) notification
 * and sets OpportunityProductNotifier.suppress = true around its insert.
 *
 * Never throws: a notification problem must not block adding the product.
 */
public with sharing class OpportunityProductNotifier {

    private static final String NOTIF_TYPE_DEV_NAME = 'Unmatched_Product_Review';

    // Set to true by code that sends its own notification for the lines it inserts.
    public static Boolean suppress = false;

    @TestVisible private static List<String> sentTitles = new List<String>();
    @TestVisible private static List<String> sentBodies = new List<String>();

    public static void handleInsert(List<OpportunityLineItem> newLines) {
        if (suppress || newLines == null || newLines.isEmpty()) {
            return;
        }
        try {
            notifyOwners(newLines);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,
                'OpportunityProductNotifier failed: ' + e.getMessage()
                + ' | ' + e.getStackTraceString());
        }
    }

    private static void notifyOwners(List<OpportunityLineItem> newLines) {
        Set<Id> lineIds = new Set<Id>();
        for (OpportunityLineItem li : newLines) {
            lineIds.add(li.Id);
        }

        List<OpportunityLineItem> lines = [
            SELECT Id, OpportunityId, Quantity, Unit_of_Measurement__c,
                   Product2.Name,
                   Opportunity.Name, Opportunity.OwnerId, Opportunity.Account.Name
            FROM OpportunityLineItem
            WHERE Id IN :lineIds
            ORDER BY CreatedDate ASC, Id ASC
        ];

        Map<Id, List<OpportunityLineItem>> byOpp = new Map<Id, List<OpportunityLineItem>>();
        for (OpportunityLineItem li : lines) {
            Id ownerId = li.Opportunity.OwnerId;
            if (ownerId == null || ownerId.getSObjectType() != User.SObjectType) {
                continue; // queues cannot receive notifications
            }
            if (!byOpp.containsKey(li.OpportunityId)) {
                byOpp.put(li.OpportunityId, new List<OpportunityLineItem>());
            }
            byOpp.get(li.OpportunityId).add(li);
        }
        if (byOpp.isEmpty()) {
            return;
        }

        List<CustomNotificationType> types = [
            SELECT Id FROM CustomNotificationType
            WHERE DeveloperName = :NOTIF_TYPE_DEV_NAME LIMIT 1
        ];
        if (types.isEmpty()) {
            return;
        }

        Map<Id, Id> ownerByOpp = new Map<Id, Id>();
        for (Id oppId : byOpp.keySet()) {
            ownerByOpp.put(oppId, byOpp.get(oppId)[0].Opportunity.OwnerId);
        }
        Map<Id, Set<String>> recipients =
            RFP_NotificationRecipients.resolve(ownerByOpp);

        for (Id oppId : byOpp.keySet()) {
            List<OpportunityLineItem> items = byOpp.get(oppId);
            OpportunityLineItem first = items[0];
            String title = buildTitle(first, items.size());
            String body = buildBody(first, items);

            if (Test.isRunningTest()) {
                sentTitles.add(title);
                sentBodies.add(body);
            }
            try {
                Messaging.CustomNotification n = new Messaging.CustomNotification();
                n.setNotificationTypeId(types[0].Id);
                n.setTitle(title);
                n.setBody(body);
                n.setTargetId(oppId);
                n.send(recipients.get(oppId));
            } catch (Exception e) {
                System.debug(LoggingLevel.WARN,
                    'Opportunity product bell failed for ' + oppId + ': ' + e.getMessage());
            }
        }
    }

    @TestVisible
    private static String buildTitle(OpportunityLineItem first, Integer count) {
        String t = '\uD83D\uDED2 ' + (count == 1
            ? 'New Product Added'
            : count + ' New Products Added');
        return t;
    }

    // Same layout as every RFP bell (RFP_NotificationFormat).
    @TestVisible
    private static String buildBody(OpportunityLineItem first, List<OpportunityLineItem> items) {
        List<String> lines = new List<String>();
        for (OpportunityLineItem li : items) {
            lines.add(RFP_NotificationFormat.product(
                li.Product2.Name, null, li.Quantity, li.Unit_of_Measurement__c));
        }

        return RFP_NotificationFormat.compose(
            new List<String>{
                RFP_NotificationFormat.field('Opportunity', first.Opportunity.Name),
                RFP_NotificationFormat.field('Account',
                    first.Opportunity.Account == null
                        ? null : first.Opportunity.Account.Name)
            },
            new List<RFP_NotificationFormat.Section>{
                new RFP_NotificationFormat.Section(
                    RFP_NotificationFormat.NEWLY_ADDED + ' Newly Added Products',
                    lines, false)
            },
            null,
            'Open the Opportunity for the complete list.'
        );
    }
}