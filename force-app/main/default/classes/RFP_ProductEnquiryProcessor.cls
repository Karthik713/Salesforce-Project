/**
 * Class Name : RFP_ProductEnquiryProcessor
 * NOTE (17-Dec-2026): Product Synonym matching is switched off (commented out, not
 * deleted). Matching is now: exact catalogue name -> Matched, otherwise Unmatched.
 * Parent relationship verification added before savepoint release.
 * Version    : PROPOSED (builds on the version live in the org on 14-Dec-2026)
 *
 * 18-Dec-2026 changes (repeat enquiries on the same email thread)
 *  - A product repeated by a LATER email that is already on the Opportunity:
 *      same quantity      -> no change, Opportunity owner gets a bell notification
 *      different quantity -> a new Product Enquiry (own Opportunity Product)
 *  - A repeated product that is still pending is moved to the latest email
 *    message (Source_Message__c), so the new message has its products.
 *  - Orphan enquiries (blank RFP Request) of the same Lead / Opportunity are
 *    re-attached to the RFP Request instead of being duplicated.
 *
 * Changes in this version
 *  - Builds the complete product name (extracted name + strength) and stores it
 *    in Product_Name_Raw__c. Strength is never appended twice.
 *  - Matches the complete normalized name against Product2.Name, then against
 *    active Product Synonyms. Strength-specific requests can therefore never match
 *    a product with a different or missing strength.
 *  - Normalizes formatting variations of strength (1000mg / 1000 MG / 1,000 mg).
 *  - Request without a strength matches the product with that exact name
 *    (e.g. "Paracetamol" -> Paracetamol). Only when no such product exists and
 *    strength variants do, it is left Unmatched with
 *    Product_Review_Status__c = 'Pending Review' (a person must pick the variant).
 *  - New Product Enquiries take their owner from the RFP Request (OwnerId).
 *  - Duplicate-enquiry key now uses the complete name, and is backward compatible
 *    with enquiries saved by the previous version (raw name + separate strength).
 *  - normalizeName / buildFullName are public so the trigger handler can reuse them.
 */
public class RFP_ProductEnquiryProcessor {

    private class ParentRelationshipException extends Exception {}

    // Units understood by the strength normalizer. Spacing is normalized only;
    // no unit conversion (1 g is NOT treated as 1000 mg).
    private static final String UNITS = 'mg|mcg|ug|g|kg|ml|l|iu';

    private static final String STATUS_MATCHED = 'Matched';
    private static final String STATUS_UNMATCHED = 'Unmatched';
    private static final String REVIEW_PENDING = 'Pending Review';

    public class ProcessorInput {

        @InvocableVariable(
            label='Extracted JSON'
            required=true
        )
        public String extractedJSON;

        @InvocableVariable(
            label='RFP Request ID'
            required=true
        )
        public Id rfpRequestId;

        @InvocableVariable(
            label='Source Email Message ID'
        )
        public Id sourceMessageId;
    }

    public class ProcessorOutput {

        @InvocableVariable(label='Success')
        public Boolean success;

        @InvocableVariable(label='Created PE Count')
        public Integer createdPECount;

        @InvocableVariable(label='Error Message')
        public String errorMessage;
    }

    // Result of a product lookup.
    @TestVisible
    private class MatchResult {
        public Id productId;
        public Boolean needsReview = false;
    }

    @InvocableMethod(
        label='Process RFP Products'
        description='Matches products and creates or updates Product Enquiry records'
    )
    public static List<ProcessorOutput> processProducts(
        List<ProcessorInput> requests
    ) {

        List<ProcessorOutput> results =
            new List<ProcessorOutput>();

        if (requests == null || requests.isEmpty()) {
            return results;
        }

        // =========================================
        // STEP 1: Collect RFP Request IDs
        // =========================================

        Set<Id> requestIds = new Set<Id>();

        for (ProcessorInput request : requests) {

            if (request != null &&
                request.rfpRequestId != null) {

                requestIds.add(request.rfpRequestId);
            }
        }

        Map<Id, RFP_Request__c> rfpMap =
            new Map<Id, RFP_Request__c>([
                SELECT Id, Opportunity__c, OwnerId, Lead__c
                FROM RFP_Request__c
                WHERE Id IN :requestIds
            ]);

        // =========================================
        // STEP 2: Build Product Catalogue Map
        // key = normalized complete Product2.Name
        // =========================================

        Map<String, List<Product2>> normalizedMatches =
            new Map<String, List<Product2>>();

        // base name (name without strength) -> number of strength variants
        Map<String, Integer> variantCounts =
            new Map<String, Integer>();

        for (Product2 product : [
            SELECT Id, Name
            FROM Product2
            WHERE IsActive = true
        ]) {

            String normalizedName =
                normalizeName(product.Name);

            if (String.isBlank(normalizedName)) {
                continue;
            }

            if (!normalizedMatches.containsKey(
                normalizedName
            )) {

                normalizedMatches.put(
                    normalizedName,
                    new List<Product2>()
                );
            }

            normalizedMatches.get(
                normalizedName
            ).add(product);

            // Count strength variants per base name
            if (hasStrength(normalizedName)) {

                String baseName = baseNameOf(normalizedName);

                if (String.isNotBlank(baseName)) {

                    Integer current =
                        variantCounts.containsKey(baseName)
                        ? variantCounts.get(baseName)
                        : 0;

                    variantCounts.put(baseName, current + 1);
                }
            }
        }

        // =========================================
        // STEP 3: Build Product Synonym Map
        // =========================================

        Map<String, List<Product2>> synonymMatches =
            new Map<String, List<Product2>>();

        // SYNONYM PROCESSING DISABLED (commented out, not deleted): the synonym map stays
        // empty, so synonyms are no longer used for matching. Remove the comment markers
        // to re-enable.
        /*
        for (RFP_Product_Synonym__c synonym : [
            SELECT Id,
                   Synonym__c,
                   Normalized_Synonym__c,
                   Product__c,
                   Product__r.Name,
                   Product__r.IsActive
            FROM RFP_Product_Synonym__c
            WHERE Active__c = true
            AND Product__c != null
            AND Product__r.IsActive = true
        ]) {

            String synonymName =
                synonym.Normalized_Synonym__c;

            if (String.isBlank(synonymName)) {
                synonymName = synonym.Synonym__c;
            }

            String normalizedSynonym =
                normalizeName(synonymName);

            if (String.isBlank(normalizedSynonym)) {
                continue;
            }

            if (!synonymMatches.containsKey(
                normalizedSynonym
            )) {

                synonymMatches.put(
                    normalizedSynonym,
                    new List<Product2>()
                );
            }

            List<Product2> matchedProducts =
                synonymMatches.get(normalizedSynonym);

            Boolean alreadyAdded = false;

            for (Product2 existingProduct :
                matchedProducts) {

                if (existingProduct.Id ==
                    synonym.Product__c) {

                    alreadyAdded = true;
                    break;
                }
            }

            if (!alreadyAdded) {

                matchedProducts.add(
                    new Product2(
                        Id = synonym.Product__c,
                        Name = synonym.Product__r.Name
                    )
                );
            }
        }
        */

        // =========================================
        // STEP 4: Process Each RFP Request
        // =========================================

        for (ProcessorInput request : requests) {

            ProcessorOutput result =
                new ProcessorOutput();

            result.success = false;
            result.createdPECount = 0;

            Savepoint requestSavepoint = null;

            try {

                if (request == null ||
                    String.isBlank(request.extractedJSON) ||
                    request.rfpRequestId == null) {

                    result.errorMessage =
                        'Extracted JSON or RFP Request ID is missing.';

                    results.add(result);
                    continue;
                }

                if (!rfpMap.containsKey(
                    request.rfpRequestId
                )) {

                    result.errorMessage =
                        'RFP Request was not found.';

                    results.add(result);
                    continue;
                }

                RFP_Request__c rfp =
                    rfpMap.get(request.rfpRequestId);

                // Same product + same quantity requested again by a later email.
                // Nothing is added to the Opportunity for these: the customer is
                // created as a NEW Lead (repeat order) after the save below.
                List<RFP_RepeatOrderLeadService.RepeatItem> repeatItems =
                    new List<RFP_RepeatOrderLeadService.RepeatItem>();

                Id rfpLeadId = rfp.Lead__c;
                Id rfpOppId = rfp.Opportunity__c;

                // =================================
                // STEP 5: Parse Extracted JSON
                // =================================

                Map<String, Object> root =
                    (Map<String, Object>)
                    JSON.deserializeUntyped(
                        request.extractedJSON
                    );

                Object productsData =
                    root.get('products');

                if (!(productsData instanceof List<Object>)) {

                    result.errorMessage =
                        'Products array is missing or invalid.';

                    results.add(result);
                    continue;
                }

                List<Object> products =
                    (List<Object>) productsData;

                // =================================
                // STEP 6: Get Existing Enquiries
                // =================================

                // The query below also picks up orphan enquiries of the same
                // Lead / Opportunity whose RFP Request is blank. They are
                // re-attached in STEP 8 ("Preserve RFP Request association"),
                // so a repeat product is never created twice.
                // key -> ALL enquiries with that complete product name. The
                // customer can ask for the same product several times with
                // different quantities; every one of them is needed to tell a
                // repeat from a new request.
                Map<String, List<Product_Enquiry__c>>
                    enquiryByKey =
                    new Map<String, List<Product_Enquiry__c>>();

                for (Product_Enquiry__c existingPE : [
                    SELECT Id,
                           RFP_Request__c,
                           Product_Name_Raw__c,
                           Product__c,
                           Product__r.Name,
                           Strength__c,
                           Quantity__c,
                           Packaging__c,
                           Unit_Raw__c,
                           Match_Status__c,
                           Specifications__c,
                           CAS_No__c,
                           Pharmacopoeia__c,
                           Opportunity__c,
                           Opportunity_Line_Item_Id__c,
                           Source_Message__c
                    FROM Product_Enquiry__c
                    WHERE RFP_Request__c =
                        :request.rfpRequestId
                    OR (RFP_Request__c = null AND (
                        (Lead__c != null AND Lead__c = :rfpLeadId) OR
                        (Opportunity__c != null AND Opportunity__c = :rfpOppId)
                    ))
                    ORDER BY RFP_Request__c NULLS LAST, CreatedDate ASC, Id ASC
                ]) {

                    String existingName =
                        existingPE.Product_Name_Raw__c;

                    if (String.isBlank(existingName) &&
                        existingPE.Product__r != null) {

                        existingName =
                            existingPE.Product__r.Name;
                    }

                    // Complete name works for both old rows
                    // (raw name + separate strength) and new rows
                    // (raw name already complete).
                    String key = buildKey(
                        buildFullName(
                            existingName,
                            existingPE.Strength__c
                        )
                    );

                    if (!enquiryByKey.containsKey(key)) {

                        enquiryByKey.put(
                            key,
                            new List<Product_Enquiry__c>()
                        );
                    }

                    enquiryByKey.get(key).add(existingPE);
                }

                List<Product_Enquiry__c> newEnquiries =
                    new List<Product_Enquiry__c>();

                Map<Id, Product_Enquiry__c>
                    updatedEnquiries =
                    new Map<Id, Product_Enquiry__c>();

                // =================================
                // STEP 7: Process Extracted Products
                // =================================

                for (Object item : products) {

                    if (!(item instanceof Map<String, Object>)) {
                        continue;
                    }

                    Map<String, Object> productData =
                        (Map<String, Object>) item;

                    String productName =
                        getString(
                            productData,
                            'product_name'
                        );

                    if (String.isBlank(productName)) {
                        continue;
                    }

                    productName = productName.trim();

                    String strength =
                        getString(
                            productData,
                            'strength'
                        );

                    // 23-Dec-2026: a strength unit that the AI returns
                    // separately belongs to the strength ("500" + "mg").
                    strength = RFP_FieldMappingService.strengthWithUnit(
                        strength,
                        productData.get('strength_unit')
                    );

                    String packaging =
                        getString(
                            productData,
                            'packaging'
                        );

                    // 23-Dec-2026: CAS number, pharmacopoeia and source of the
                    // product line. A value that is not a picklist value stays
                    // in the specification text.
                    String casNumber =
                        getString(productData, 'cas_number');

                    String pharmacopoeia =
                        RFP_FieldMappingService.picklistValue(
                            Product_Enquiry__c.Pharmacopoeia__c,
                            productData.get('pharmacopoeia')
                        );

                    String lineSource =
                        RFP_FieldMappingService.picklistValue(
                            Product_Enquiry__c.Source__c,
                            productData.get('source')
                        );

                    String unit =
                        getString(
                            productData,
                            'unit_of_measurement'
                        );

                    Decimal incomingQuantity =
                        getDecimal(
                            productData,
                            'quantity'
                        );

                    // Complete incoming name, e.g. "Metformin 1000 mg".
                    // Quantity and order unit are never part of it.
                    String fullName =
                        buildFullName(
                            productName,
                            strength
                        );

                    String key = buildKey(fullName);

                    // Choose the enquiry this product belongs to (see
                    // selectEnquiry): the one of the current email, a repeat
                    // that is already on the Opportunity, a pending one, or none.
                    EnquirySelection selection =
                        selectEnquiry(
                            enquiryByKey.get(key),
                            request.sourceMessageId,
                            incomingQuantity
                        );

                    // =============================
                    // STEP 7B: Repeat of a product that is ALREADY on the
                    // Opportunity, coming from a LATER email
                    // =============================
                    //  - same quantity as ANY earlier request of that product
                    //                       -> duplicate: no change, the
                    //                          Opportunity owner is notified.
                    //  - different quantity -> a genuinely new request: a NEW
                    //                          Product Enquiry is created for
                    //                          this email (falls through to
                    //                          STEP 9). The earlier enquiries and
                    //                          their Opportunity Products are
                    //                          not touched.

                    if (selection.duplicate) {

                        MatchResult repeatMatch =
                            findMatchedProduct(
                                fullName,
                                normalizedMatches,
                                synonymMatches,
                                variantCounts
                            );

                        RFP_RepeatOrderLeadService.RepeatItem repeatItem =
                            new RFP_RepeatOrderLeadService.RepeatItem();
                        repeatItem.rawName = fullName;
                        repeatItem.strength = strength;
                        repeatItem.packaging = packaging;
                        repeatItem.unitRaw = unit;
                        repeatItem.quantity = incomingQuantity;
                        repeatItem.productId = repeatMatch.productId;
                        repeatItem.sourceMessageId = request.sourceMessageId;
                        repeatItems.add(repeatItem);

                        continue;
                    }

                    Product_Enquiry__c enquiry = selection.enquiry;

                    // =============================
                    // STEP 8: Update Existing PE
                    // =============================

                    if (enquiry != null) {

                        Boolean changed = false;

                        // Update quantity

                        if (incomingQuantity != null &&
                            incomingQuantity !=
                                enquiry.Quantity__c) {

                            enquiry.Quantity__c =
                                incomingQuantity;

                            changed = true;
                        }

                        // Update packaging

                        if (String.isNotBlank(packaging) &&
                            packaging !=
                                enquiry.Packaging__c) {

                            enquiry.Packaging__c =
                                packaging;

                            changed = true;
                        }

                        // Update raw unit

                        if (String.isNotBlank(unit) &&
                            unit != enquiry.Unit_Raw__c) {

                            enquiry.Unit_Raw__c = unit;

                            changed = true;
                        }

                        // Fill a missing CAS number / pharmacopoeia

                        if (String.isNotBlank(casNumber) &&
                            String.isBlank(enquiry.CAS_No__c)) {

                            enquiry.CAS_No__c = casNumber.left(255);

                            changed = true;
                        }

                        if (pharmacopoeia != null &&
                            String.isBlank(enquiry.Pharmacopoeia__c)) {

                            enquiry.Pharmacopoeia__c = pharmacopoeia;

                            changed = true;
                        }

                        // Preserve RFP Request association

                        if (enquiry.RFP_Request__c == null) {

                            enquiry.RFP_Request__c =
                                request.rfpRequestId;

                            changed = true;
                        }

                        // A later email repeats a product that is still pending
                        // (not yet on the Opportunity): move the enquiry to the
                        // latest email message, so the new message has its
                        // products and the acknowledgement email is sent for it.

                        if (request.sourceMessageId != null &&
                            enquiry.Id != null &&
                            enquiry.Source_Message__c !=
                                request.sourceMessageId) {

                            enquiry.Source_Message__c =
                                request.sourceMessageId;

                            changed = true;
                        }

                        // Link existing Opportunity if missing

                        if (enquiry.Opportunity__c == null &&
                            rfp.Opportunity__c != null) {

                            enquiry.Opportunity__c =
                                rfp.Opportunity__c;

                            changed = true;
                        }

                        // Recheck previously unmatched products.
                        // Do not replace an approved Product lookup.

                        if (enquiry.Product__c == null &&
                            String.isBlank(
                                enquiry.Opportunity_Line_Item_Id__c
                            )) {

                            MatchResult recheck =
                                findMatchedProduct(
                                    fullName,
                                    normalizedMatches,
                                    synonymMatches,
                                    variantCounts
                                );

                            if (recheck.productId != null) {

                                enquiry.Product__c =
                                    recheck.productId;

                                enquiry.Match_Status__c =
                                    STATUS_MATCHED;

                                changed = true;
                            }
                        }

                        if (changed) {

                            enquiry.Specifications__c =
                                RFP_FieldMappingService.productSpecifications(
                                    buildSpecifications(
                                        enquiry.Strength__c,
                                        enquiry.Packaging__c
                                    ),
                                    productData
                                );

                            if (enquiry.Id != null) {

                                updatedEnquiries.put(
                                    enquiry.Id,
                                    enquiry
                                );
                            }
                        }

                        continue;
                    }

                    // =============================
                    // STEP 9: Create New PE
                    // =============================

                    enquiry = new Product_Enquiry__c();

                    // Always associate with RFP Request

                    enquiry.RFP_Request__c = rfp.Id;

                    // Same owner as the RFP Request

                    enquiry.OwnerId =
                        rfp.OwnerId;

                    // Link the Lead at insert time so the "Product Enquiry
                    // Unmatched" flow can find the Lead owner.
                    enquiry.Lead__c =
                        rfp.Lead__c;

                    enquiry.Source_Message__c =
                        request.sourceMessageId;

                    // Complete incoming name, including strength

                    enquiry.Product_Name_Raw__c =
                        fullName;

                    enquiry.Strength__c = strength;

                    enquiry.Packaging__c = packaging;

                    enquiry.Quantity__c =
                        incomingQuantity;

                    enquiry.Unit_Raw__c = unit;

                    enquiry.Specifications__c =
                        RFP_FieldMappingService.productSpecifications(
                            buildSpecifications(
                                strength,
                                packaging
                            ),
                            productData
                        );

                    if (String.isNotBlank(casNumber)) {
                        enquiry.CAS_No__c = casNumber.left(255);
                    }

                    if (pharmacopoeia != null) {
                        enquiry.Pharmacopoeia__c = pharmacopoeia;
                    }

                    if (lineSource != null) {
                        enquiry.Source__c = lineSource;
                    }

                    // Associate existing Opportunity
                    // if it is already available.

                    if (rfp.Opportunity__c != null) {

                        enquiry.Opportunity__c =
                            rfp.Opportunity__c;
                    }

                    // Default status

                    enquiry.Match_Status__c =
                        STATUS_UNMATCHED;

                    // =============================
                    // STEP 10: Product Matching
                    // =============================

                    MatchResult match =
                        findMatchedProduct(
                            fullName,
                            normalizedMatches,
                            synonymMatches,
                            variantCounts
                        );

                    if (match.productId != null) {

                        enquiry.Product__c =
                            match.productId;

                        enquiry.Match_Status__c =
                            STATUS_MATCHED;

                    } else if (match.needsReview) {

                        // Ambiguous: stays Unmatched so the existing
                        // "Product Enquiry Unmatched" flow notifies the
                        // reviewer; flagged for manual review.
                        enquiry.Product_Review_Status__c =
                            REVIEW_PENDING;
                    }

                    // Save both matched and unmatched PEs

                    newEnquiries.add(enquiry);

                    // Prevent duplicates within same JSON

                    if (!enquiryByKey.containsKey(key)) {

                        enquiryByKey.put(
                            key,
                            new List<Product_Enquiry__c>()
                        );
                    }

                    enquiryByKey.get(key).add(enquiry);
                }

                // =================================
                // STEP 11: Save Product Enquiries
                // =================================

                if (!updatedEnquiries.isEmpty() ||
                    !newEnquiries.isEmpty()) {

                    requestSavepoint =
                        Database.setSavepoint();
                }

                if (!updatedEnquiries.isEmpty()) {

                    update updatedEnquiries.values();
                }

                if (!newEnquiries.isEmpty()) {

                    insert newEnquiries;
                }

                // Verify the persisted parent after synchronous automation.
                Set<Id> savedIds = new Set<Id>();
                savedIds.addAll(updatedEnquiries.keySet());
                for (Product_Enquiry__c savedPE : newEnquiries) {
                    savedIds.add(savedPE.Id);
                }
                if (!savedIds.isEmpty()) {
                    List<Product_Enquiry__c> savedRows = [
                        SELECT Id, RFP_Request__c
                        FROM Product_Enquiry__c
                        WHERE Id IN :savedIds
                    ];
                    if (savedRows.size() != savedIds.size()) {
                        throw new ParentRelationshipException(
                            'One or more saved Product Enquiries could not be found.'
                        );
                    }
                    for (Product_Enquiry__c savedPE : savedRows) {
                        if (savedPE.RFP_Request__c != rfp.Id) {
                            throw new ParentRelationshipException(
                                'Incorrect RFP Request on Product Enquiry ' + savedPE.Id
                            );
                        }
                    }
                }

                if (requestSavepoint != null) {

                    Database.releaseSavepoint(
                        requestSavepoint
                    );

                    requestSavepoint = null;
                }

                // Repeat of a product already on the Opportunity (same
                // quantity): create the customer as a new Lead. Never breaks
                // processing.

                if (!repeatItems.isEmpty()) {

                    try {

                        RFP_RepeatOrderLeadService.createRepeatOrderLead(
                            rfp.Id,
                            rfp.Opportunity__c,
                            repeatItems
                        );

                    } catch (Exception repeatException) {

                        System.debug(
                            LoggingLevel.ERROR,
                            'RFP repeat-order Lead failed: ' +
                            repeatException.getMessage()
                        );
                    }
                }

                // =================================
                // STEP 12: Return Success
                // =================================

                result.success = true;

                result.createdPECount =
                    newEnquiries.size();

                System.debug(
                    LoggingLevel.INFO,
                    'RFP Request ID: ' +
                    request.rfpRequestId
                );

                System.debug(
                    LoggingLevel.INFO,
                    'New Product Enquiries: ' +
                    newEnquiries.size()
                );

                System.debug(
                    LoggingLevel.INFO,
                    'Updated Product Enquiries: ' +
                    updatedEnquiries.size()
                );

            } catch (Exception e) {

                if (requestSavepoint != null) {

                    Database.rollback(
                        requestSavepoint
                    );

                    Database.releaseSavepoint(
                        requestSavepoint
                    );
                }

                result.success = false;

                result.createdPECount = 0;

                result.errorMessage =
                    'Product processing failed: ' +
                    e.getMessage();

                RFP_EmailProcessingQueueable.logFailure(
                    'Product Matching',
                    request == null ? null : request.rfpRequestId,
                    result.errorMessage
                );

                System.debug(
                    LoggingLevel.ERROR,
                    result.errorMessage
                );

                System.debug(
                    LoggingLevel.ERROR,
                    e.getStackTraceString()
                );
            }

            results.add(result);
        }

        return results;
    }

    // =============================================
    // WHICH EXISTING ENQUIRY DOES THIS PRODUCT BELONG TO
    // =============================================

    @TestVisible
    private class EnquirySelection {
        public Product_Enquiry__c enquiry;      // null = create a new one
        public Boolean duplicate = false;       // true = nothing to do, notify
    }

    // sameKey: every enquiry with this complete product name (RFP Request
    // first, then orphans). messageId: the email being processed.
    //  1. An enquiry of THIS email (flow re-run, or the product twice in the
    //     same email) is always reused.
    //  2. Otherwise, if an earlier email already had the product added to the
    //     Opportunity with the SAME quantity (any of them, not only the first)
    //     it is a duplicate.
    //  3. Otherwise a pending enquiry (not yet on the Opportunity) is moved to
    //     this email.
    //  4. Otherwise, if the product was added earlier with a DIFFERENT quantity
    //     a new enquiry is created.
    //  5. Anything else keeps the old behaviour (the first enquiry).
    //  The same product twice in one email with different quantities gives
    //  two enquiries (see the check inside the loop).
    @TestVisible
    private static EnquirySelection selectEnquiry(
        List<Product_Enquiry__c> sameKey,
        Id messageId,
        Decimal incomingQuantity
    ) {

        EnquirySelection result = new EnquirySelection();

        if (sameKey == null || sameKey.isEmpty()) {
            return result;
        }

        if (messageId == null) {
            result.enquiry = sameKey[0];
            return result;
        }

        Product_Enquiry__c current = null;
        Product_Enquiry__c pending = null;
        Boolean addedEarlier = false;
        Boolean skippedInRun = false;

        for (Product_Enquiry__c pe : sameKey) {

            if (pe.Source_Message__c == messageId) {

                // The same product listed twice in ONE email with DIFFERENT
                // quantities (e.g. 200 kg and 10 kg) is two requests: the one
                // created a moment ago in this run is not reused.
                if (pe.Id == null &&
                    incomingQuantity != null &&
                    pe.Quantity__c != incomingQuantity) {

                    skippedInRun = true;
                    continue;
                }

                if (current == null) {
                    current = pe;
                }

                continue;
            }

            if (String.isNotBlank(pe.Opportunity_Line_Item_Id__c)) {

                addedEarlier = true;

                if (incomingQuantity == null ||
                    incomingQuantity == pe.Quantity__c) {

                    result.duplicate = true;
                }

            } else if (pending == null) {

                pending = pe;
            }
        }

        if (current != null) {
            result.enquiry = current;
            result.duplicate = false;
        } else if (result.duplicate) {
            result.enquiry = null;
        } else if (pending != null) {
            result.enquiry = pending;
        } else if (!addedEarlier && !skippedInRun) {
            result.enquiry = sameKey[0];
        }

        return result;
    }

    // =============================================
    // PRODUCT MATCHING METHOD
    // =============================================
    // Priority: 1) exact complete name in the catalogue
    //           2) active Product Synonym
    // A request with no strength, for which strength variants exist,
    // is never auto-matched (manual review).

    @TestVisible
    private static MatchResult findMatchedProduct(
        String fullName,
        Map<String, List<Product2>> normalizedMatches,
        Map<String, List<Product2>> synonymMatches,
        Map<String, Integer> variantCounts
    ) {

        MatchResult result = new MatchResult();

        String normalizedProductName =
            normalizeName(fullName);

        if (String.isBlank(normalizedProductName)) {
            return result;
        }

        Boolean strengthMissing =
            !hasStrength(normalizedProductName);

        Boolean variantsExist =
            strengthMissing &&
            variantCounts.containsKey(normalizedProductName) &&
            variantCounts.get(normalizedProductName) > 0;

        // First preference: Product Catalogue

        if (normalizedMatches.containsKey(
            normalizedProductName
        )) {

            List<Product2> matches =
                normalizedMatches.get(
                    normalizedProductName
                );

            if (matches.size() == 1) {

                result.productId = matches[0].Id;
                return result;
            }

            // Duplicate catalogue names.

            result.needsReview = true;
            return result;
        }

        // Second preference: Product Synonym -- DISABLED (commented out, not deleted)
        /*

        if (synonymMatches.containsKey(
            normalizedProductName
        )) {

            List<Product2> synonymProducts =
                synonymMatches.get(
                    normalizedProductName
                );

            if (synonymProducts.size() == 1) {

                result.productId = synonymProducts[0].Id;
                return result;
            }

            // Conflicting synonyms: manual review.
            result.needsReview = true;
            return result;
        }
        */

        // No exact or synonym match. If strength is missing and
        // variants exist, a person must choose the right one.

        if (variantsExist) {
            result.needsReview = true;
        }

        return result;
    }

    // =============================================
    // COMPLETE PRODUCT NAME
    // =============================================
    // "Metformin" + "1000 mg"       -> "Metformin 1000 mg"
    // "Metformin 1000mg" + "1000 mg" -> "Metformin 1000mg" (not repeated)
    // "Omeprazole" + null            -> "Omeprazole" (strength never invented)

    public static String buildFullName(
        String productName,
        String strength
    ) {

        if (String.isBlank(productName)) {
            return productName;
        }

        String name = productName.trim()
            .replaceAll('\\s+', ' ');

        if (String.isBlank(strength)) {
            return name;
        }

        String cleanStrength = strength.trim()
            .replaceAll('\\s+', ' ');

        String normalizedName = normalizeName(name);
        String normalizedStrength = normalizeName(cleanStrength);

        if (String.isBlank(normalizedStrength)) {
            return name;
        }

        // Already present (whole-token match)?
        if ((' ' + normalizedName + ' ').contains(
            ' ' + normalizedStrength + ' '
        )) {
            return name;
        }

        return name + ' ' + cleanStrength;
    }

    // =============================================
    // DUPLICATE PREVENTION KEY
    // =============================================

    private static String buildKey(String fullName) {

        return normalizeName(fullName);
    }

    // =============================================
    // NORMALIZE FOR PRODUCT / SYNONYM MATCHING
    // =============================================
    // Lower case, "1,000" -> "1000", "1000mg" -> "1000 mg",
    // punctuation removed, spaces collapsed.

    public static String normalizeName(String value) {

        if (String.isBlank(value)) {
            return '';
        }

        String normalized =
            value.toLowerCase().trim();

        normalized =
            normalized.replace('&', ' and ');

        // 1,000 -> 1000
        normalized =
            normalized.replaceAll(
                '(\\d),(\\d{3})',
                '$1$2'
            );

        // 1000mg -> 1000 mg
        normalized =
            normalized.replaceAll(
                '(\\d)\\s*(' + UNITS + ')(?![a-z0-9])',
                '$1 $2'
            );

        normalized =
            normalized.replaceAll(
                '[^a-z0-9 ]',
                ' '
            );

        normalized =
            normalized.replaceAll(
                '\\s+',
                ' '
            ).trim();

        return normalized;
    }

    // Does an already normalized name contain a strength (number + unit)?
    @TestVisible
    private static Boolean hasStrength(String normalizedName) {

        if (String.isBlank(normalizedName)) {
            return false;
        }

        Pattern p = Pattern.compile(
            '\\b\\d+(?: \\d+)? (?:' + UNITS + ')\\b'
        );

        return p.matcher(normalizedName).find();
    }

    // Normalized name without the strength part:
    // "metformin 1000 mg" -> "metformin"
    @TestVisible
    private static String baseNameOf(String normalizedName) {

        return normalizedName.replaceAll(
            ' \\d+(?: \\d+)? (?:' + UNITS + ')\\b.*$',
            ''
        ).trim();
    }

    // =============================================
    // BUILD PRODUCT SPECIFICATIONS
    // =============================================

    private static String buildSpecifications(
        String strength,
        String packaging
    ) {

        // Only available values are shown; blank when there are none.
        List<String> parts = new List<String>();

        if (String.isNotBlank(strength)) {
            parts.add('Strength: ' + strength);
        }

        if (String.isNotBlank(packaging)) {
            parts.add('Packaging: ' + packaging);
        }

        return parts.isEmpty() ? null : String.join(parts, '; ');
    }

    // =============================================
    // GET STRING VALUE FROM JSON
    // =============================================

    private static String getString(
        Map<String, Object> data,
        String fieldName
    ) {

        Object value = data.get(fieldName);

        if (value == null) {
            return null;
        }

        String stringValue =
            String.valueOf(value).trim();

        if (String.isBlank(stringValue) ||
            stringValue.equalsIgnoreCase('null')) {

            return null;
        }

        return stringValue;
    }

    // =============================================
    // GET DECIMAL VALUE FROM JSON
    // =============================================

    private static Decimal getDecimal(
        Map<String, Object> data,
        String fieldName
    ) {

        Object value = data.get(fieldName);

        if (value == null) {
            return null;
        }

        try {

            return Decimal.valueOf(
                String.valueOf(value)
            );

        } catch (Exception e) {

            return null;
        }
    }
}