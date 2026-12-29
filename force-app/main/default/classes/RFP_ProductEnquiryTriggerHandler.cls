/**
 * Class Name : RFP_ProductEnquiryTriggerHandler
 *
 * Changes in this version
 *  - Creates a Product Synonym automatically
 *      (a) when a Product Gap is set to Status = Resolved with a Resolved Product
 *          (handleGapResolved, called by RFP_ProductGapTrigger), or
 *      (b) when a Product Enquiry review is completed with Product Review Decision =
 *          'Existing Product Found' and a valid Product.
 *  - Conflicting mappings are NOT created; a Task is raised for the user.
 *  - NEW: sends the customer acknowledgement email when a Product Enquiry is
 *    added to the Opportunity (Opportunity Product created) or rejected
 *    (Product Review Status = Gap Rejected). The email is sent only when every
 *    enquiry of that email message is added or rejected
 *    (RFP_EnquiryAcknowledgementService.sendForMessages).
 *  - Existing Opportunity Product behaviour is unchanged.
 */
public class RFP_ProductEnquiryTriggerHandler {
    // 17-Dec-2026: Product Gap / Product Synonym functionality is DISABLED. The code is
    // commented out (not deleted). handleGapResolved is kept as an empty method so that
    // RFP_ProductGapTrigger still compiles.

    private static Set<Id> processingIds = new Set<Id>();

    private static final String DECISION_EXISTING = 'Existing Product Found';
    private static final String STATUS_GAP_REJECTED = 'Gap Rejected';
    private static final String GAP_RESOLVED = 'Resolved';
    private static final String SYNONYM_SOURCE = 'Customer RFP';
    private static final String UNMATCHED_REJECTED = 'Rejected';

    @TestVisible private static Integer conflictTasksCreated = 0; // kept: referenced by existing tests

    public static void handleAfterUpdate(
        List<Product_Enquiry__c> newRecords,
        Map<Id, Product_Enquiry__c> oldMap
    ) {

        // Synonym creation: DISABLED (commented out, not deleted)
        /*
        try {

            createSynonyms(newRecords, oldMap);

        } catch (Exception e) {

            System.debug(
                LoggingLevel.ERROR,
                'RFP synonym creation failed: ' +
                e.getMessage()
            );
        }
        */

        // Acknowledgement trigger points: an enquiry has just been added to
        // the Opportunity (Opportunity Product created) or has been rejected.
        Set<Id> ackMessageIds = new Set<Id>();

        for (Product_Enquiry__c ackPE : newRecords) {

            Product_Enquiry__c ackOld = oldMap.get(ackPE.Id);

            if (ackOld == null || ackPE.Source_Message__c == null) {
                continue;
            }

            Boolean nowAdded =
                String.isNotBlank(ackPE.Opportunity_Line_Item_Id__c) &&
                String.isBlank(ackOld.Opportunity_Line_Item_Id__c);

            // Rejected by the Lead Owner (Unmatched Status = Rejected)
            Boolean nowRejected =
                ackPE.Unmatched_Status__c == UNMATCHED_REJECTED &&
                ackOld.Unmatched_Status__c != UNMATCHED_REJECTED;

            if (nowAdded || nowRejected) { 
                ackMessageIds.add(ackPE.Source_Message__c);
            }
        }

        Set<Id> enquiryIds = new Set<Id>();

        for (Product_Enquiry__c newPE : newRecords) {

            Product_Enquiry__c oldPE =
                oldMap.get(newPE.Id);

            if (oldPE == null) {
                continue;
            }

            // Process only products that become matched
            // or receive a product after being unmatched.

            Boolean becameMatched =
                newPE.Match_Status__c == 'Matched' &&
                (
                    oldPE.Match_Status__c != 'Matched' ||
                    (
                        oldPE.Product__c == null &&
                        newPE.Product__c != null
                    )
                );

            // Validate required information.

            Boolean isEligible =
                newPE.Product__c != null &&
                newPE.Opportunity__c != null &&
                newPE.RFP_Request__c != null &&
                newPE.Quantity__c != null &&
                newPE.Quantity__c > 0 &&
                String.isBlank(
                    newPE.Opportunity_Line_Item_Id__c
                );

            if (
                (becameMatched || (newPE.Match_Status__c == 'Matched' &&
                    oldPE.RFP_Request__c == null && newPE.RFP_Request__c != null)) &&
                isEligible &&
                !processingIds.contains(newPE.Id)
            ) {
                enquiryIds.add(newPE.Id);
            }
        }

        if (enquiryIds.isEmpty()) {
            sendAcknowledgements(ackMessageIds);
            return;
        }

        processingIds.addAll(enquiryIds);

        try {

            // Reuse existing pricing and
            // Opportunity Product creation logic.

            RFP_OpportunityProductHandler.createOpportunityProductsForExisting(
                    enquiryIds,
                    enquiryIds
                );

        } finally {

            processingIds.removeAll(enquiryIds);
        }

        // Also check the messages of the enquiries that were just added:
        // the Opportunity Product was created above, and the update of the
        // enquiry's Opportunity Product Id may not re-enter this trigger.
        Set<Id> addedMessageIds = new Set<Id>(ackMessageIds);

        for (Product_Enquiry__c added : [
            SELECT Source_Message__c
            FROM Product_Enquiry__c
            WHERE Id IN :enquiryIds
            AND Source_Message__c != null
        ]) {
            addedMessageIds.add(added.Source_Message__c);
        }

        sendAcknowledgements(addedMessageIds);
    }

    // Sends the acknowledgement only when every enquiry of the email message
    // is added or rejected. A failure here never breaks the existing logic.
    private static void sendAcknowledgements(Set<Id> messageIds) {

        if (messageIds == null || messageIds.isEmpty()) {
            return;
        }

        try {

            RFP_EnquiryAcknowledgementService.sendForMessages(messageIds);

        } catch (Exception e) {

            System.debug(
                LoggingLevel.ERROR,
                'RFP acknowledgement email failed: ' + e.getMessage()
            );
        }
    }
    // Restore a cleared parent or infer a unique compatible RFP.
    public static void populateRFPRequest(
        List<Product_Enquiry__c> enquiries,
        Map<Id, Product_Enquiry__c> oldMap
    ) {
        Set<Id> opportunityIds = new Set<Id>();
        Set<Id> leadIds = new Set<Id>();
        for (Product_Enquiry__c pe : enquiries) {
            if (pe.RFP_Request__c != null) continue;
            Product_Enquiry__c oldPE = oldMap == null ? null : oldMap.get(pe.Id);
            if (oldPE != null && oldPE.RFP_Request__c != null) {
                pe.RFP_Request__c = oldPE.RFP_Request__c;
                continue;
            }
            if (pe.Opportunity__c != null) opportunityIds.add(pe.Opportunity__c);
            if (pe.Lead__c != null) leadIds.add(pe.Lead__c);
        }
        if (opportunityIds.isEmpty() && leadIds.isEmpty()) return;
        Map<Id, List<RFP_Request__c>> byOpportunity = new Map<Id, List<RFP_Request__c>>();
        Map<Id, List<RFP_Request__c>> byLead = new Map<Id, List<RFP_Request__c>>();
        for (RFP_Request__c rfp : [
            SELECT Id, Lead__c, Opportunity__c FROM RFP_Request__c
            WHERE Opportunity__c IN :opportunityIds OR Lead__c IN :leadIds
        ]) {
            if (rfp.Opportunity__c != null) {
                if (!byOpportunity.containsKey(rfp.Opportunity__c))
                    byOpportunity.put(rfp.Opportunity__c, new List<RFP_Request__c>());
                byOpportunity.get(rfp.Opportunity__c).add(rfp);
            }
            if (rfp.Lead__c != null) {
                if (!byLead.containsKey(rfp.Lead__c))
                    byLead.put(rfp.Lead__c, new List<RFP_Request__c>());
                byLead.get(rfp.Lead__c).add(rfp);
            }
        }
        for (Product_Enquiry__c pe : enquiries) {
            if (pe.RFP_Request__c != null) continue;
            if (pe.Opportunity__c != null && byOpportunity.containsKey(pe.Opportunity__c)) {
                List<RFP_Request__c> matches = byOpportunity.get(pe.Opportunity__c);
                if (matches.size() == 1 && (pe.Lead__c == null || matches[0].Lead__c == pe.Lead__c))
                    pe.RFP_Request__c = matches[0].Id;
                continue;
            }
            if (pe.Lead__c != null && byLead.containsKey(pe.Lead__c)) {
                List<RFP_Request__c> matches = byLead.get(pe.Lead__c);
                if (matches.size() == 1 && (matches[0].Opportunity__c == null ||
                    pe.Opportunity__c == null || matches[0].Opportunity__c == pe.Opportunity__c))
                    pe.RFP_Request__c = matches[0].Id;
            }
        }
    }

    // =============================================
    // PATH A (DISABLED, commented out): PRODUCT ENQUIRY, EXISTING PRODUCT FOUND
    // =============================================
    /*

    private static void createSynonyms(
        List<Product_Enquiry__c> newRecords,
        Map<Id, Product_Enquiry__c> oldMap
    ) {

        Set<Id> candidateIds = new Set<Id>();

        for (Product_Enquiry__c pe : newRecords) {

            Product_Enquiry__c oldPE = oldMap.get(pe.Id);

            if (oldPE == null ||
                pe.Product__c == null ||
                pe.Product_Review_Status__c == STATUS_GAP_REJECTED) {

                continue;
            }

            if (pe.Product_Review_Decision__c == DECISION_EXISTING &&
                (
                    oldPE.Product_Review_Decision__c !=
                        pe.Product_Review_Decision__c ||
                    oldPE.Product__c != pe.Product__c
                )) {

                candidateIds.add(pe.Id);
            }
        }

        if (candidateIds.isEmpty()) {
            return;
        }

        List<SynonymCandidate> candidates = new List<SynonymCandidate>();

        for (Product_Enquiry__c pe : [
            SELECT Id,
                   Product_Name_Raw__c,
                   Strength__c,
                   Product__c,
                   Product__r.Name,
                   Product__r.IsActive
            FROM Product_Enquiry__c
            WHERE Id IN :candidateIds
        ]) {

            if (pe.Product__r == null || !pe.Product__r.IsActive) {
                continue;
            }

            candidates.add(new SynonymCandidate(
                RFP_ProductEnquiryProcessor.buildFullName(
                    pe.Product_Name_Raw__c,
                    pe.Strength__c
                ),
                pe.Product__c,
                pe.Product__r.Name,
                pe.Id
            ));
        }

        saveSynonyms(candidates);
    }
    */

    // =============================================
    // PATH B: PRODUCT GAP RESOLVED -- DISABLED
    // =============================================
    // Empty on purpose: RFP_ProductGapTrigger still calls this method.
    // The original body is kept below, commented out.

    public static void handleGapResolved(
        List<Product_Gap__c> newRecords,
        Map<Id, Product_Gap__c> oldMap
    ) {
        // Product Synonym creation from a resolved Product Gap is disabled.
    }

    /* ORIGINAL handleGapResolved (DISABLED)
    public static void handleGapResolved(
        List<Product_Gap__c> newRecords,
        Map<Id, Product_Gap__c> oldMap
    ) {

        try {

            Map<Id, Product_Gap__c> resolvedGaps =
                new Map<Id, Product_Gap__c>();
            Set<Id> productIds = new Set<Id>();

            for (Product_Gap__c gap : newRecords) {

                Product_Gap__c oldGap = oldMap.get(gap.Id);

                if (oldGap == null ||
                    gap.Status__c != GAP_RESOLVED ||
                    gap.Resolved_Product__c == null ||
                    String.isBlank(gap.Raw_Product_Name__c)) {

                    continue;
                }

                // Only when the resolution has just been completed.
                if (oldGap.Status__c != GAP_RESOLVED ||
                    oldGap.Resolved_Product__c != gap.Resolved_Product__c) {

                    resolvedGaps.put(gap.Id, gap);
                    productIds.add(gap.Resolved_Product__c);
                }
            }

            if (resolvedGaps.isEmpty()) {
                return;
            }

            Map<Id, Product2> products = new Map<Id, Product2>([
                SELECT Id, Name, IsActive
                FROM Product2
                WHERE Id IN :productIds
            ]);

            List<SynonymCandidate> candidates =
                new List<SynonymCandidate>();

            for (Product_Gap__c gap : resolvedGaps.values()) {

                Product2 product = products.get(gap.Resolved_Product__c);

                if (product == null || !product.IsActive) {
                    continue;
                }

                candidates.add(new SynonymCandidate(
                    gap.Raw_Product_Name__c.trim(),
                    product.Id,
                    product.Name,
                    gap.Id
                ));
            }

            saveSynonyms(candidates);

        } catch (Exception e) {

            System.debug(
                LoggingLevel.ERROR,
                'RFP synonym creation from Product Gap failed: ' +
                e.getMessage()
            );
        }
    }
    */

    /* SHARED synonym helpers (DISABLED)

    private class SynonymCandidate {

        String incoming;
        Id productId;
        String productName;
        Id whatId;      // record the conflict Task is attached to
        String key;

        SynonymCandidate(
            String incoming,
            Id productId,
            String productName,
            Id whatId
        ) {
            this.incoming = incoming;
            this.productId = productId;
            this.productName = productName;
            this.whatId = whatId;
        }
    }

    private static void saveSynonyms(List<SynonymCandidate> candidates) {

        // 1. Normalize; skip names equal to the Product's own name.

        List<SynonymCandidate> work = new List<SynonymCandidate>();
        Set<String> normalizedKeys = new Set<String>();

        for (SynonymCandidate c : candidates) {

            String normalized =
                RFP_ProductEnquiryProcessor.normalizeName(c.incoming);

            if (String.isBlank(normalized) ||
                normalized ==
                    RFP_ProductEnquiryProcessor.normalizeName(
                        c.productName
                    )) {

                continue;
            }

            c.key = normalized;
            work.add(c);
            normalizedKeys.add(normalized);
        }

        if (work.isEmpty()) {
            return;
        }

        // 2. Existing synonyms (active or not) with the same name.
        //    SOQL string equality is case-insensitive, which also covers
        //    legacy manual synonyms such as 'PCC'.

        Map<String, Set<Id>> synonymProductsByKey =
            new Map<String, Set<Id>>();

        for (RFP_Product_Synonym__c existing : [
            SELECT Id, Product__c, Normalized_Synonym__c, Synonym__c
            FROM RFP_Product_Synonym__c
            WHERE Normalized_Synonym__c IN :normalizedKeys
            OR Synonym__c IN :normalizedKeys
        ]) {

            String key = RFP_ProductEnquiryProcessor.normalizeName(
                String.isBlank(existing.Normalized_Synonym__c)
                    ? existing.Synonym__c
                    : existing.Normalized_Synonym__c
            );

            if (!synonymProductsByKey.containsKey(key)) {
                synonymProductsByKey.put(key, new Set<Id>());
            }

            synonymProductsByKey.get(key).add(existing.Product__c);
        }

        // 3. Catalogue names (an incoming name equal to a different
        //    Product's name is a conflict, not a synonym).

        Map<String, Set<Id>> productsByKey =
            new Map<String, Set<Id>>();

        for (Product2 product : [
            SELECT Id, Name
            FROM Product2
            WHERE IsActive = true
        ]) {

            String key =
                RFP_ProductEnquiryProcessor.normalizeName(product.Name);

            if (!normalizedKeys.contains(key)) {
                continue;
            }

            if (!productsByKey.containsKey(key)) {
                productsByKey.put(key, new Set<Id>());
            }

            productsByKey.get(key).add(product.Id);
        }

        // 4. Decide: create, skip (duplicate) or flag (conflict).

        List<RFP_Product_Synonym__c> toInsert =
            new List<RFP_Product_Synonym__c>();
        List<Task> conflictTasks = new List<Task>();
        Map<String, Id> plannedProductByKey = new Map<String, Id>();

        for (SynonymCandidate c : work) {

            Set<Id> mapped = new Set<Id>();

            if (synonymProductsByKey.containsKey(c.key)) {
                mapped.addAll(synonymProductsByKey.get(c.key));
            }

            if (productsByKey.containsKey(c.key)) {
                mapped.addAll(productsByKey.get(c.key));
            }

            if (plannedProductByKey.containsKey(c.key)) {
                mapped.add(plannedProductByKey.get(c.key));
            }

            if (mapped.isEmpty()) {

                toInsert.add(new RFP_Product_Synonym__c(
                    Name = c.incoming.abbreviate(80),
                    Synonym__c = c.incoming,
                    Normalized_Synonym__c = c.key,
                    Product__c = c.productId,
                    Active__c = true,
                    Source__c = SYNONYM_SOURCE
                ));

                plannedProductByKey.put(c.key, c.productId);

            } else if (mapped.size() == 1 &&
                       mapped.contains(c.productId)) {

                // Duplicate: same name already mapped to the same Product.
                continue;

            } else {

                // Conflict: the name already points to another Product.
                conflictTasks.add(new Task(
                    Subject = 'Conflicting Product Synonym - manual review: ' +
                        c.incoming,
                    Description = 'The name "' + c.incoming +
                        '" is already mapped to a different Product (as a ' +
                        'synonym or as a Product name). No synonym was ' +
                        'created. Please review the mapping.',
                    WhatId = c.whatId,
                    OwnerId = UserInfo.getUserId(),
                    Status = 'Not Started',
                    Priority = 'Normal',
                    ActivityDate = Date.today().addDays(2)
                ));
            }
        }

        // 5. Save. Partial success so one bad record never blocks the rest.

        if (!toInsert.isEmpty()) {

            List<Database.SaveResult> saveResults =
                Database.insert(toInsert, false);

            for (Integer i = 0; i < saveResults.size(); i++) {

                if (!saveResults[i].isSuccess()) {

                    System.debug(
                        LoggingLevel.ERROR,
                        'RFP synonym not created for ' +
                        toInsert[i].Synonym__c + ': ' +
                        saveResults[i].getErrors()[0].getMessage()
                    );
                }
            }
        }

        if (!conflictTasks.isEmpty()) {

            Database.insert(conflictTasks, false);
            conflictTasksCreated += conflictTasks.size();
        }
    }
    */
}