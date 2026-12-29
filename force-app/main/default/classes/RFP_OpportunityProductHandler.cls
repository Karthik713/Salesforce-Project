public class RFP_OpportunityProductHandler {

    private static final String NOTIFICATION_TYPE = 'Unmatched_Product_Review';
    private static final String NOTIFICATION_TITLE = '\uD83D\uDCCB RFP Product Processing Completed';
    private static Set<Id> newlyLinked = new Set<Id>();
    private static Boolean reportUnmatched = true;
    @TestVisible private static List<String> sentNotificationBodies = new List<String>();
    private static final String PRICING_REVIEW_NOTE =
        'Pricing review required: zero-priced entry created or used by RFP automation.';

    // Reuse the existing Opportunity pricing path after Lead conversion.
    public static void createOpportunityProducts(List<Lead> leads) {
        if (leads == null || leads.isEmpty()) return;
        Map<Id, Id> leadToOpportunity = new Map<Id, Id>();
        for (Lead l : leads) {
            if (l.IsConverted && l.ConvertedOpportunityId != null) {
                leadToOpportunity.put(l.Id, l.ConvertedOpportunityId);
            }
        }
        if (leadToOpportunity.isEmpty()) return;
        Set<Id> leadIds = leadToOpportunity.keySet();
        // The RFP Request of the thread must know the new Contact, Account and
        // Opportunity BEFORE the products are added: the customer email
        // ("Opportunity Created") needs them.
        linkRfpRequestsToConversion(leads);
        Set<Id> enquiryIds = new Set<Id>();
        Set<Id> firstLinks = new Set<Id>();
        List<Product_Enquiry__c> changes = new List<Product_Enquiry__c>();
        for (Product_Enquiry__c pe : [
            SELECT Id, Lead__c, Opportunity__c, Opportunity_Line_Item_Id__c
            FROM Product_Enquiry__c WHERE Lead__c IN :leadIds
        ]) {
            Id oppId = leadToOpportunity.get(pe.Lead__c);
            if (pe.Opportunity__c != null && pe.Opportunity__c != oppId) {
                continue;
            }
            enquiryIds.add(pe.Id);
            if (pe.Opportunity__c == null) {
                pe.Opportunity__c = oppId;
                changes.add(pe);
                firstLinks.add(pe.Id);
            }
        }
        if (!changes.isEmpty()) update changes;
        // Lead conversion: the notification lists only the products that were
        // added (matched). Unmatched products are not mentioned.
        createOpportunityProductsForExisting(enquiryIds, firstLinks, false);
    }

    // Lead conversion: copy the converted Contact, Account and Opportunity to
    // the RFP Request(s) of the Lead. Only blank fields are filled; values that
    // are already set are never overwritten. A failure here never stops the
    // conversion.
    private static void linkRfpRequestsToConversion(List<Lead> leads) {
        Map<Id, Lead> convertedById = new Map<Id, Lead>();

        for (Lead l : leads) {
            if (l.IsConverted && l.ConvertedOpportunityId != null) {
                convertedById.put(l.Id, l);
            }
        }

        if (convertedById.isEmpty()) return;

        List<RFP_Request__c> toUpdate = new List<RFP_Request__c>();

        for (RFP_Request__c rfp : [
            SELECT Id, Lead__c, Contact__c, Account__c, Opportunity__c
            FROM RFP_Request__c
            WHERE Lead__c IN :convertedById.keySet()
        ]) {
            Lead converted = convertedById.get(rfp.Lead__c);
            Boolean changed = false;

            if (rfp.Contact__c == null && converted.ConvertedContactId != null) {
                rfp.Contact__c = converted.ConvertedContactId;
                changed = true;
            }

            if (rfp.Account__c == null && converted.ConvertedAccountId != null) {
                rfp.Account__c = converted.ConvertedAccountId;
                changed = true;
            }

            if (rfp.Opportunity__c == null) {
                rfp.Opportunity__c = converted.ConvertedOpportunityId;
                changed = true;
            }

            if (changed) toUpdate.add(rfp);
        }

        if (toUpdate.isEmpty()) return;

        List<Database.SaveResult> results = Database.update(toUpdate, false);

        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                System.debug(
                    LoggingLevel.ERROR,
                    'RFP Request ' + toUpdate[i].Id +
                    ' could not be linked to the converted Lead: ' +
                    firstError(results[i].getErrors())
                );
            }
        }
    }

    // Create Opportunity Products for existing Opportunities.
    // Each product is processed independently. Missing or inactive Price Book
    // Entries are created or reactivated (zero price, never overwriting an
    // existing price), unmatched products are reported, and one consolidated
    // notification is sent per Opportunity.
    public static void createOpportunityProductsForExisting(
        Set<Id> productEnquiryIds
    ) {
        createOpportunityProductsForExisting(
            productEnquiryIds,
            new Set<Id>()
        );
    }

    // newlyLinkedEnquiryIds: Product Enquiries linked to the Opportunity for
    // the first time in this run (supplied by RFP_CustomerMatchingService).
    // Unmatched products and failures are reported only for those, so a
    // repeated email or reprocessing never repeats a notification. Products
    // added or zero-priced are reported once because the Product Enquiry is
    // stamped with its Opportunity Product Id.
    public static void createOpportunityProductsForExisting(
        Set<Id> productEnquiryIds,
        Set<Id> newlyLinkedEnquiryIds
    ) {
        createOpportunityProductsForExisting(
            productEnquiryIds,
            newlyLinkedEnquiryIds,
            true
        );
    }

    // includeUnmatched = false: unmatched products are left out of the
    // notification (used for Lead conversion).
    public static void createOpportunityProductsForExisting(
        Set<Id> productEnquiryIds,
        Set<Id> newlyLinkedEnquiryIds,
        Boolean includeUnmatched
    ) {
        if (productEnquiryIds == null || productEnquiryIds.isEmpty()) {
            return;
        }

        reportUnmatched = includeUnmatched == null || includeUnmatched;

        newlyLinked = newlyLinkedEnquiryIds == null
            ? new Set<Id>()
            : newlyLinkedEnquiryIds;

        List<Product_Enquiry__c> enquiries = [
            SELECT Id,
                   Name,
                   Product_Name_Raw__c,
                   Product__c,
                   Product__r.Name,
                   Quantity__c,
                   Strength__c,
                   Unit__c,
                   Match_Status__c,
                   Opportunity__c,
                   Opportunity_Line_Item_Id__c,
                   RFP_Request__c
            FROM Product_Enquiry__c
            WHERE Id IN :productEnquiryIds
            AND Opportunity__c != null
        ];

        if (enquiries.isEmpty()) {
            return;
        }

        Set<Id> opportunityIds = new Set<Id>();

        for (Product_Enquiry__c pe : enquiries) {
            opportunityIds.add(pe.Opportunity__c);
        }

        Map<Id, Opportunity> opportunities =
            new Map<Id, Opportunity>([
                SELECT Id, Name, OwnerId, Pricebook2Id, CurrencyIsoCode
                FROM Opportunity
                WHERE Id IN :opportunityIds
            ]);

        Map<Id, OppOutcome> outcomes = new Map<Id, OppOutcome>();
        List<Product_Enquiry__c> candidates =
            new List<Product_Enquiry__c>();

        // Classify each Product Enquiry independently.
        for (Product_Enquiry__c pe : enquiries) {

            if (!opportunities.containsKey(pe.Opportunity__c)) {
                continue;
            }

            // Already added to the Opportunity: nothing to do on reprocessing.
            if (!String.isBlank(pe.Opportunity_Line_Item_Id__c)) {
                continue;
            }

            OppOutcome outcome = getOutcome(outcomes, pe.Opportunity__c);

            if (pe.Match_Status__c == 'Matched' && pe.Product__c != null) {

                if (pe.Quantity__c == null || pe.Quantity__c <= 0) {
                    addFailed(outcome, pe, label(pe) + ' (quantity is missing)');
                } else {
                    candidates.add(pe);
                }

            } else if (reportUnmatched && newlyLinked.contains(pe.Id)) {
                // Unmatched products are reported once, when first linked
                // (never after Lead conversion).
                outcome.unmatched.add(rawLabel(pe));
            }
        }

        if (!candidates.isEmpty()) {
            processMatchedEnquiries(candidates, opportunities, outcomes);
        }

        sendNotifications(opportunities, outcomes);
    }

    private static void processMatchedEnquiries(
        List<Product_Enquiry__c> candidates,
        Map<Id, Opportunity> opportunities,
        Map<Id, OppOutcome> outcomes
    ) {
        Id standardPricebookId = getStandardPricebookId();

        Set<Id> candidateOppIds = new Set<Id>();

        for (Product_Enquiry__c pe : candidates) {
            candidateOppIds.add(pe.Opportunity__c);
        }

        // Assign the Standard Price Book only where none is assigned.
        // Existing (custom) Price Books are preserved.
        List<Opportunity> toAssign = new List<Opportunity>();

        for (Id oppId : candidateOppIds) {
            Opportunity opp = opportunities.get(oppId);

            if (opp.Pricebook2Id == null) {
                toAssign.add(new Opportunity(
                    Id = oppId,
                    Pricebook2Id = standardPricebookId
                ));
            }
        }

        Map<Id, String> blockedOpportunities = new Map<Id, String>();

        if (!toAssign.isEmpty()) {
            List<Database.SaveResult> assignResults =
                Database.update(toAssign, false);

            for (Integer i = 0; i < toAssign.size(); i++) {
                if (assignResults[i].isSuccess()) {
                    opportunities.get(toAssign[i].Id).Pricebook2Id =
                        standardPricebookId;
                } else {
                    blockedOpportunities.put(
                        toAssign[i].Id,
                        firstError(assignResults[i].getErrors())
                    );
                }
            }
        }

        List<Product_Enquiry__c> active = new List<Product_Enquiry__c>();

        for (Product_Enquiry__c pe : candidates) {
            if (blockedOpportunities.containsKey(pe.Opportunity__c)) {
                addFailed(getOutcome(outcomes, pe.Opportunity__c), pe,
                    label(pe) + ' (Price Book could not be assigned: ' +
                    blockedOpportunities.get(pe.Opportunity__c) + ')');
            } else {
                active.add(pe);
            }
        }

        if (active.isEmpty()) {
            return;
        }

        Set<Id> pricebookIds = new Set<Id>{ standardPricebookId };
        Set<Id> productIds = new Set<Id>();
        Set<Id> activeOppIds = new Set<Id>();

        for (Product_Enquiry__c pe : active) {
            pricebookIds.add(opportunities.get(pe.Opportunity__c).Pricebook2Id);
            productIds.add(pe.Product__c);
            activeOppIds.add(pe.Opportunity__c);
        }

        // Existing Price Book Entries (active and inactive) in one query.
        Map<String, PricebookEntry> entryByKey =
            new Map<String, PricebookEntry>();

        for (PricebookEntry existing : [
            SELECT Id, Pricebook2Id, Product2Id, UnitPrice, IsActive,
                   CurrencyIsoCode
            FROM PricebookEntry
            WHERE Pricebook2Id IN :pricebookIds
            AND Product2Id IN :productIds
        ]) {
            entryByKey.put(
                entryKey(
                    existing.Pricebook2Id,
                    existing.Product2Id,
                    existing.CurrencyIsoCode
                ),
                existing
            );
        }

        // Plan the missing / inactive entries, Standard first.
        Map<String, PricebookEntry> standardToCreate =
            new Map<String, PricebookEntry>();
        Map<String, PricebookEntry> customToCreate =
            new Map<String, PricebookEntry>();
        Map<String, String> customNeedsStandard =
            new Map<String, String>();
        Map<String, Id> reactivateKeys = new Map<String, Id>();

        for (Product_Enquiry__c pe : active) {
            Opportunity opp = opportunities.get(pe.Opportunity__c);
            String currencyCode = opp.CurrencyIsoCode;

            String standardKey = entryKey(
                standardPricebookId, pe.Product__c, currencyCode
            );

            planEntry(
                standardPricebookId, pe.Product__c, currencyCode,
                entryByKey, standardToCreate, reactivateKeys
            );

            if (opp.Pricebook2Id != standardPricebookId) {
                String customKey = entryKey(
                    opp.Pricebook2Id, pe.Product__c, currencyCode
                );

                planEntry(
                    opp.Pricebook2Id, pe.Product__c, currencyCode,
                    entryByKey, customToCreate, reactivateKeys
                );

                customNeedsStandard.put(customKey, standardKey);
            }
        }

        Map<String, String> entryErrors = new Map<String, String>();
        Set<String> zeroPriceKeys = new Set<String>();

        // Reactivate inactive entries without touching their price.
        if (!reactivateKeys.isEmpty()) {
            List<String> keys = new List<String>(reactivateKeys.keySet());
            List<PricebookEntry> toReactivate = new List<PricebookEntry>();

            for (String key : keys) {
                toReactivate.add(new PricebookEntry(
                    Id = reactivateKeys.get(key),
                    IsActive = true
                ));
            }

            List<Database.SaveResult> reactivateResults =
                Database.update(toReactivate, false);

            for (Integer i = 0; i < keys.size(); i++) {
                if (reactivateResults[i].isSuccess()) {
                    entryByKey.get(keys[i]).IsActive = true;
                } else {
                    entryErrors.put(
                        keys[i],
                        firstError(reactivateResults[i].getErrors())
                    );
                }
            }
        }

        insertEntries(standardToCreate, entryByKey, entryErrors, zeroPriceKeys);

        // A custom entry needs its Standard entry to exist first.
        for (String customKey : new List<String>(customToCreate.keySet())) {
            String standardKey = customNeedsStandard.get(customKey);

            if (entryErrors.containsKey(standardKey)) {
                entryErrors.put(
                    customKey,
                    'Standard Price Book Entry failed: ' +
                    entryErrors.get(standardKey)
                );
                customToCreate.remove(customKey);
            }
        }

        insertEntries(customToCreate, entryByKey, entryErrors, zeroPriceKeys);

        // Existing Opportunity Products, to prevent duplicates. Each line is
        // tied to the RFP Request(s) whose Product Enquiries created or
        // linked it, so a repeated email (same RFP Request) is told apart
        // from a genuinely new request (a different RFP Request).
        Map<Id, Set<Id>> requestsByLine = new Map<Id, Set<Id>>();

        for (Product_Enquiry__c linked : [
            SELECT RFP_Request__c, Opportunity_Line_Item_Id__c
            FROM Product_Enquiry__c
            WHERE Opportunity__c IN :activeOppIds
            AND Opportunity_Line_Item_Id__c != null
        ]) {
            Id linkedLineId;

            try {
                linkedLineId = Id.valueOf(linked.Opportunity_Line_Item_Id__c);
            } catch (Exception e) {
                continue;
            }

            if (!requestsByLine.containsKey(linkedLineId)) {
                requestsByLine.put(linkedLineId, new Set<Id>());
            }

            if (linked.RFP_Request__c != null) {
                requestsByLine.get(linkedLineId).add(linked.RFP_Request__c);
            }
        }

        Map<Id, OpportunityLineItem> existingLinesById = new Map<Id, OpportunityLineItem>();
        Map<String, List<Id>> existingLineItems =
            new Map<String, List<Id>>();

        for (OpportunityLineItem li : [
            SELECT Id, OpportunityId, Product2Id, Strength__c, Quantity, Unit_of_Measurement__c
            FROM OpportunityLineItem
            WHERE OpportunityId IN :activeOppIds
            AND Product2Id IN :productIds
        ]) {
            existingLinesById.put(li.Id, li);
            String key = lineKey(li.OpportunityId, li.Product2Id, li.Strength__c);

            if (!existingLineItems.containsKey(key)) {
                existingLineItems.put(key, new List<Id>());
            }

            existingLineItems.get(key).add(li.Id);
        }

        List<OpportunityLineItem> newLineItems =
            new List<OpportunityLineItem>();
        List<String> newLineKeys = new List<String>();
        Map<String, List<Product_Enquiry__c>> enquiriesByLineKey =
            new Map<String, List<Product_Enquiry__c>>();
        Map<Id, Product_Enquiry__c> enquiriesToUpdate =
            new Map<Id, Product_Enquiry__c>();

        // Same product and quantity already on the Opportunity: these become a
        // new repeat-order Lead (see RFP_RepeatOrderLeadService).
        List<Product_Enquiry__c> repeatEnquiries = new List<Product_Enquiry__c>();

        for (Product_Enquiry__c pe : active) {
            Opportunity opp = opportunities.get(pe.Opportunity__c);
            OppOutcome outcome = getOutcome(outcomes, pe.Opportunity__c);
            String baseKey = lineKey(
                pe.Opportunity__c, pe.Product__c, pe.Strength__c
            );
            String lineItemKey = baseKey + ':' + String.valueOf(pe.RFP_Request__c) +
                ':' + String.valueOf(pe.Quantity__c);

            // The product is already on the Opportunity for this same RFP
            // Request (a repeat of the same request) or was added manually
            // (no Product Enquiry owns it): link to it, never duplicate and
            // never change its quantity or price. A line owned only by a
            // different RFP Request means this is a genuinely new request,
            // which gets its own Opportunity Product.
            Id reusableLineId = null;

            if (existingLineItems.containsKey(baseKey)) {
                for (Id candidateLineId : existingLineItems.get(baseKey)) {
                    Set<Id> owners = requestsByLine.get(candidateLineId);

                    OpportunityLineItem existingLine = existingLinesById.get(candidateLineId);
                    Boolean sameQuantity = existingLine.Quantity == pe.Quantity__c;
                    Boolean manualCompatible = (owners == null || owners.isEmpty()) &&
                        sameQuantity &&
                        existingLine.Unit_of_Measurement__c == pe.Unit__c;
                    // Same RFP Request AND same quantity = a repeat. The same
                    // product with a different quantity is a new request and
                    // gets its own Opportunity Product.
                    if (manualCompatible || (owners != null && owners.contains(pe.RFP_Request__c) && sameQuantity)) {

                        reusableLineId = candidateLineId;
                        break;
                    }
                }
            }

            if (reusableLineId != null) {
                // Same product and quantity already on the Opportunity: it is
                // NOT added again. The customer is created as a new Lead
                // (repeat order) and this enquiry moves to that Lead.
                repeatEnquiries.add(pe);
                continue;
            }

            // Same product twice in this run: share one line item.
            if (enquiriesByLineKey.containsKey(lineItemKey)) {
                enquiriesByLineKey.get(lineItemKey).add(pe);
                continue;
            }

            String standardKey = entryKey(
                standardPricebookId, pe.Product__c, opp.CurrencyIsoCode
            );
            String pricebookEntryKey = entryKey(
                opp.Pricebook2Id, pe.Product__c, opp.CurrencyIsoCode
            );

            if (entryErrors.containsKey(pricebookEntryKey)) {
                addFailed(outcome, pe,
                    label(pe) + ' (' + entryErrors.get(pricebookEntryKey) + ')');
                continue;
            }

            if (entryErrors.containsKey(standardKey)) {
                addFailed(outcome, pe,
                    label(pe) + ' (' + entryErrors.get(standardKey) + ')');
                continue;
            }

            PricebookEntry entry = entryByKey.get(pricebookEntryKey);

            if (entry == null || entry.Id == null || !entry.IsActive) {
                addFailed(outcome, pe,
                    label(pe) + ' (no usable Price Book Entry)');
                continue;
            }

            OpportunityLineItem oli = new OpportunityLineItem();
            oli.OpportunityId = pe.Opportunity__c;
            oli.PricebookEntryId = entry.Id;
            oli.Quantity = pe.Quantity__c;
            oli.UnitPrice = entry.UnitPrice;
            oli.Strength__c = pe.Strength__c;
            oli.Unit_of_Measurement__c = pe.Unit__c;

            if (entry.UnitPrice == 0) {
                oli.Description = PRICING_REVIEW_NOTE;
            }

            newLineItems.add(oli);
            newLineKeys.add(lineItemKey);
            enquiriesByLineKey.put(
                lineItemKey,
                new List<Product_Enquiry__c>{ pe }
            );
        }

        createRepeatOrderLeads(repeatEnquiries);

        if (!newLineItems.isEmpty()) {
            // The RFP handler sends its own notification for these lines.
            OpportunityProductNotifier.suppress = true;
            List<Database.SaveResult> insertResults;
            try {
                insertResults = Database.insert(newLineItems, false);
            } finally {
                OpportunityProductNotifier.suppress = false;
            }

            for (Integer i = 0; i < newLineItems.size(); i++) {
                OpportunityLineItem oli = newLineItems[i];

                for (Product_Enquiry__c pe :
                        enquiriesByLineKey.get(newLineKeys[i])) {

                    OppOutcome outcome =
                        getOutcome(outcomes, pe.Opportunity__c);

                    if (insertResults[i].isSuccess()) {
                        pe.Opportunity_Line_Item_Id__c =
                            String.valueOf(oli.Id);
                        enquiriesToUpdate.put(pe.Id, pe);

                        if (zeroPriceKeys.contains(entryKey(standardPricebookId, pe.Product__c, opportunities.get(pe.Opportunity__c).CurrencyIsoCode)) ||
                            zeroPriceKeys.contains(entryKey(opportunities.get(pe.Opportunity__c).Pricebook2Id, pe.Product__c, opportunities.get(pe.Opportunity__c).CurrencyIsoCode))) {
                            outcome.zeroPriced.add(label(pe) + (oli.UnitPrice == 0 ? ' (zero price)' : ' (existing custom price retained)'));
                        } else {
                            outcome.added.add(label(pe));
                        }
                    } else {
                        addFailed(outcome, pe,
                            label(pe) + ' (' +
                            firstError(insertResults[i].getErrors()) + ')');
                    }
                }
            }
        }

        if (!enquiriesToUpdate.isEmpty()) {
            List<Product_Enquiry__c> updateList =
                enquiriesToUpdate.values();

            List<Database.SaveResult> updateResults =
                Database.update(updateList, false);

            for (Integer i = 0; i < updateList.size(); i++) {
                if (!updateResults[i].isSuccess()) {
                    addFailed(
                        getOutcome(outcomes, updateList[i].Opportunity__c),
                        updateList[i],
                        label(updateList[i]) +
                        ' (could not link Opportunity Product: ' +
                        firstError(updateResults[i].getErrors()) + ')'
                    );
                }
            }
        }
    }

    // Failures are reported only the first time a Product Enquiry is linked
    // to the Opportunity, so a repeated email does not repeat the same alert.
    private static void addFailed(
        OppOutcome outcome,
        Product_Enquiry__c pe,
        String text
    ) {
        if (newlyLinked.contains(pe.Id)) {
            outcome.failed.add(text);
        } else {
            System.debug(LoggingLevel.WARN, 'RFP product not processed: ' + text);
        }
    }

    private static void planEntry(
        Id pricebookId,
        Id productId,
        String currencyCode,
        Map<String, PricebookEntry> entryByKey,
        Map<String, PricebookEntry> createMap,
        Map<String, Id> reactivateKeys
    ) {
        String key = entryKey(pricebookId, productId, currencyCode);
        PricebookEntry existing = entryByKey.get(key);

        if (existing == null) {
            if (!createMap.containsKey(key)) {
                createMap.put(key, new PricebookEntry(
                    Pricebook2Id = pricebookId,
                    Product2Id = productId,
                    UnitPrice = 0,
                    IsActive = true,
                    CurrencyIsoCode = currencyCode
                ));
            }
        } else if (!existing.IsActive) {
            reactivateKeys.put(key, existing.Id);
        }
    }

    private static void insertEntries(
        Map<String, PricebookEntry> createMap,
        Map<String, PricebookEntry> entryByKey,
        Map<String, String> entryErrors,
        Set<String> zeroPriceKeys
    ) {
        if (createMap.isEmpty()) {
            return;
        }

        List<String> keys = new List<String>(createMap.keySet());
        List<PricebookEntry> entries = new List<PricebookEntry>();

        for (String key : keys) {
            entries.add(createMap.get(key));
        }

        List<Database.SaveResult> results = Database.insert(entries, false);

        for (Integer i = 0; i < keys.size(); i++) {
            if (results[i].isSuccess()) {
                entryByKey.put(keys[i], entries[i]);
                zeroPriceKeys.add(keys[i]);
            } else {
                entryErrors.put(keys[i], firstError(results[i].getErrors()));
            }
        }
    }

    private static void sendNotifications(
        Map<Id, Opportunity> opportunities,
        Map<Id, OppOutcome> outcomes
    ) {
        List<Id> notifyOppIds = new List<Id>();

        for (Id oppId : outcomes.keySet()) {
            if (outcomes.get(oppId).hasContent()) {
                notifyOppIds.add(oppId);
            }
        }

        if (notifyOppIds.isEmpty()) {
            return;
        }

        if (Test.isRunningTest()) {
            for (Id oppId : notifyOppIds) {
                sentNotificationBodies.add(
                    buildBody(opportunities.get(oppId), outcomes.get(oppId))
                );
            }
        }

        List<CustomNotificationType> notificationTypes = [
            SELECT Id
            FROM CustomNotificationType
            WHERE DeveloperName = :NOTIFICATION_TYPE
            LIMIT 1
        ];

        if (notificationTypes.isEmpty()) {
            System.debug(
                LoggingLevel.ERROR,
                'RFP notification type ' + NOTIFICATION_TYPE + ' not found.'
            );
            return;
        }

        Map<Id, Id> ownerByOpp = new Map<Id, Id>();
        for (Id oppId : notifyOppIds) {
            ownerByOpp.put(oppId, opportunities.get(oppId).OwnerId);
        }
        Map<Id, Set<String>> recipients =
            RFP_NotificationRecipients.resolve(ownerByOpp);

        for (Id oppId : notifyOppIds) {
            Opportunity opp = opportunities.get(oppId);
            String ownerId = String.valueOf(opp.OwnerId);

            // Custom notifications can only be sent to Users.
            if (!ownerId.startsWith('005')) {
                continue;
            }

            try {
                Messaging.CustomNotification notification =
                    new Messaging.CustomNotification();

                notification.setNotificationTypeId(notificationTypes[0].Id);
                notification.setTitle(buildTitle(outcomes.get(oppId)));
                notification.setBody(buildBody(opp, outcomes.get(oppId)));
                notification.setTargetId(opp.Id);
                notification.send(recipients.get(opp.Id));

            } catch (Exception e) {
                System.debug(
                    LoggingLevel.ERROR,
                    'RFP product notification failed for ' + opp.Id + ': ' +
                    e.getMessage()
                );
                RFP_EmailProcessingQueueable.logFailure(
                    'Notification',
                    opp.Id,
                    'Product notification failed: ' + e.getMessage()
                );
            }
        }
    }

    private static String buildTitle(OppOutcome outcome) {
        if (!outcome.added.isEmpty() || !outcome.zeroPriced.isEmpty()) {
            Integer n = outcome.added.size();
            return '\uD83D\uDED2 ' + (n > 1
                ? n + ' Products Added to Opportunity'
                : 'Products Added to Opportunity');
        }

        return NOTIFICATION_TITLE;
    }

    // Intentionally does nothing: the "Customer Requested Same Product Again"
    // notification was removed. The method is kept so RFP_ProductEnquiryProcessor
    // still compiles. A repeated product with the same quantity is still NOT
    // added to the Opportunity again; the owner is just no longer notified.
    public static void notifyDuplicateEnquiries(
        Id rfpRequestId,
        List<String> labels
    ) {
    }

    // Same layout as every RFP bell (RFP_NotificationFormat): only the products
    // of this run, each once, and "+ N more" when the body would be too long.
    private static String buildBody(Opportunity opp, OppOutcome outcome) {
        String oppName = String.isBlank(opp.Name) ? '' : opp.Name;
        Integer newlyAdded = outcome.added.size() +
            outcome.zeroPriced.size() + outcome.unmatched.size();

        List<String> header = new List<String>{
            RFP_NotificationFormat.field('Opportunity', oppName.abbreviate(80))
        };

        if (newlyAdded > 0) {
            header.add('');
            header.add(RFP_NotificationFormat.NEWLY_ADDED +
                ' Newly Added Products: ' + newlyAdded);
        }

        return RFP_NotificationFormat.compose(
            header,
            new List<RFP_NotificationFormat.Section>{
                section(RFP_NotificationFormat.MATCHED +
                    ' Matched Products', outcome.added),
                section(RFP_NotificationFormat.MATCHED +
                    ' Matched Products \u2013 Review Pricing', outcome.zeroPriced),
                section(RFP_NotificationFormat.UNMATCHED +
                    ' Unmatched Products', outcome.unmatched),
                section(RFP_NotificationFormat.REJECTED +
                    ' Could Not Be Processed', outcome.failed)
            },
            null,
            'Open the Opportunity for the complete list.'
        );
    }

    // "Paracetamol 500 mg - 100 kg" -> one bullet "Paracetamol 500 mg – 100 kg".
    private static RFP_NotificationFormat.Section section(
        String heading,
        List<String> labels
    ) {
        List<String> lines = new List<String>();

        for (String label : labels) {
            lines.add(RFP_NotificationFormat.fromLabel(label));
        }

        return new RFP_NotificationFormat.Section(heading, lines, false);
    }

    // Groups the repeated enquiries by RFP Request and Opportunity and creates one
    // repeat-order Lead for each group. A failure never stops the processing.
    private static void createRepeatOrderLeads(List<Product_Enquiry__c> repeats) {
        if (repeats == null || repeats.isEmpty()) {
            return;
        }

        Map<String, List<RFP_RepeatOrderLeadService.RepeatItem>> itemsByKey =
            new Map<String, List<RFP_RepeatOrderLeadService.RepeatItem>>();
        Map<String, Id> requestByKey = new Map<String, Id>();
        Map<String, Id> oppByKey = new Map<String, Id>();

        for (Product_Enquiry__c pe : repeats) {
            if (pe.RFP_Request__c == null) {
                continue;
            }
            String key = String.valueOf(pe.RFP_Request__c) + ':' + String.valueOf(pe.Opportunity__c);

            RFP_RepeatOrderLeadService.RepeatItem item =
                new RFP_RepeatOrderLeadService.RepeatItem();
            item.existingEnquiryId = pe.Id;
            item.rawName = !String.isBlank(pe.Product_Name_Raw__c)
                ? pe.Product_Name_Raw__c
                : (pe.Product__r != null ? pe.Product__r.Name : pe.Name);
            item.strength = pe.Strength__c;
            item.quantity = pe.Quantity__c;
            item.unitRaw = pe.Unit__c;
            item.productId = pe.Product__c;

            if (!itemsByKey.containsKey(key)) {
                itemsByKey.put(key, new List<RFP_RepeatOrderLeadService.RepeatItem>());
                requestByKey.put(key, pe.RFP_Request__c);
                oppByKey.put(key, pe.Opportunity__c);
            }
            itemsByKey.get(key).add(item);
        }

        for (String key : itemsByKey.keySet()) {
            try {
                RFP_RepeatOrderLeadService.createRepeatOrderLead(
                    requestByKey.get(key), oppByKey.get(key), itemsByKey.get(key)
                );
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR,
                    'Repeat order Lead failed: ' + e.getMessage());
            }
        }
    }

    private static Id getStandardPricebookId() {
        if (Test.isRunningTest()) {
            return Test.getStandardPricebookId();
        }

        List<Pricebook2> standardPricebooks = [
            SELECT Id
            FROM Pricebook2
            WHERE IsStandard = true
            LIMIT 1
        ];

        if (standardPricebooks.isEmpty()) {
            throw new ExistingOpportunityProductException(
                'The Standard Price Book was not found.'
            );
        }

        return standardPricebooks[0].Id;
    }

    private static OppOutcome getOutcome(
        Map<Id, OppOutcome> outcomes,
        Id opportunityId
    ) {
        if (!outcomes.containsKey(opportunityId)) {
            outcomes.put(opportunityId, new OppOutcome());
        }

        return outcomes.get(opportunityId);
    }

    private static String entryKey(
        Id pricebookId,
        Id productId,
        String currencyCode
    ) {
        return String.valueOf(pricebookId) + ':' +
            String.valueOf(productId) + ':' +
            String.valueOf(currencyCode);
    }

    private static String lineKey(
        Id opportunityId,
        Id productId,
        String strength
    ) {
        return String.valueOf(opportunityId) + ':' +
            String.valueOf(productId) + ':' +
            (String.isBlank(strength) ? '' : strength.trim().toLowerCase());
    }

    private static String firstError(List<Database.Error> errors) {
        return (errors == null || errors.isEmpty())
            ? 'Unknown error'
            : errors[0].getMessage();
    }

    private static String label(Product_Enquiry__c pe) {
        String name = pe.Product__r != null && !String.isBlank(pe.Product__r.Name)
            ? pe.Product__r.Name
            : (String.isBlank(pe.Product_Name_Raw__c)
                ? pe.Name
                : pe.Product_Name_Raw__c);

        return quantityLabel(name, pe);
    }

    private static String rawLabel(Product_Enquiry__c pe) {
        String name = String.isBlank(pe.Product_Name_Raw__c)
            ? pe.Name
            : pe.Product_Name_Raw__c;

        return quantityLabel(name, pe);
    }

    private static String quantityLabel(String name, Product_Enquiry__c pe) {
        String result = name;

        if (pe.Quantity__c != null) {
            result += ' - ' + pe.Quantity__c.stripTrailingZeros().toPlainString();

            if (!String.isBlank(pe.Unit__c)) {
                result += ' ' + pe.Unit__c;
            }
        }

        return result;
    }

    private class OppOutcome {
        public List<String> added = new List<String>();
        public List<String> zeroPriced = new List<String>();
        public List<String> unmatched = new List<String>();
        public List<String> failed = new List<String>();
        public List<String> duplicates = new List<String>();

        public Boolean hasContent() {
            return !(
                added.isEmpty() &&
                zeroPriced.isEmpty() &&
                unmatched.isEmpty() &&
                failed.isEmpty()
            );
        }
    }

    public class ExistingOpportunityProductException extends Exception {}
}