/**
 * Class Name    : RFP_CustomerDataConsolidationService
 * Version       : 2.0
 * Updated Date  : 11-Dec-2026
 * Developer Name: krishna G
 *
 * Description:
 * Consolidates customer and company details from all
 * email messages associated with an RFP Email Thread.
 *
 * Version History:
 * V1.0 - Initial customer data consolidation using AI JSON.
 * V2.0 - Requester Email is sourced from the original
 *        Email Thread sender instead of AI-extracted JSON.
 *        Added null checks and optimized record updates.
 * V3.0 - 23-Dec-2026: every extracted customer, company and
 *        requirement detail of the thread is consolidated by
 *        RFP_FieldMappingService and stored on the RFP Request
 *        (AI Response, Requester Name, Packaging, Payment
 *        Details, Delivery Terms, Region). Conflicting customer
 *        details are written to the processing log.
 */

public with sharing class RFP_CustomerDataConsolidationService {

    public class ConsolidationInput {

        @InvocableVariable(
            label='RFP Request ID'
            required=true
        )
        public Id rfpRequestId;
    }

    public class ConsolidationOutput {

        @InvocableVariable(label='Success')
        public Boolean success;

        @InvocableVariable(label='Message')
        public String message;

        @InvocableVariable(label='RFP Request ID')
        public Id rfpRequestId;
    }

    @InvocableMethod(
        label='Consolidate RFP Customer Data'
        description='Combines extracted customer details from all email messages in an RFP thread and uses the original sender email.'
    )
    public static List<ConsolidationOutput> consolidate(
        List<ConsolidationInput> inputs
    ) {

        List<ConsolidationOutput> outputs =
            new List<ConsolidationOutput>();

        // 1. Validate inputs
        if (inputs == null || inputs.isEmpty()) {
            return outputs;
        }

        Set<Id> requestIds = new Set<Id>();

        for (ConsolidationInput input : inputs) {

            if (input != null &&
                input.rfpRequestId != null) {

                requestIds.add(input.rfpRequestId);
            }
        }

        // 2. Retrieve RFP Requests and original sender email
        Map<Id, RFP_Request__c> requestMap =
            new Map<Id, RFP_Request__c>([
                SELECT Id,
                       Email_Thread__c,
                       Email_Thread__r.Requester_Email__c,
                       Requester_First_Name__c,
                       Requester_Last_Name__c,
                       Requester_Email__c,
                       Requester_Phone__c,
                       Company_Name__c,
                       Address__c,
                       Requester_Name__c,
                       Packaging__c,
                       Payment_Details__c,
                       Delivery_Terms__c,
                       Region__c,
                       AI_Response__c
                FROM RFP_Request__c
                WHERE Id IN :requestIds
            ]);

        Map<Id, Map<String, String>> consolidatedByRequest =
            new Map<Id, Map<String, String>>();

        // V3.0: the complete consolidated extraction of each request.
        Map<Id, Map<String, Object>> extractionByRequest =
            new Map<Id, Map<String, Object>>();

        Set<Id> threadIds = new Set<Id>();

        Map<Id, Set<Id>> requestIdsByThread =
            new Map<Id, Set<Id>>();

        // 3. Prepare consolidation maps
        for (RFP_Request__c requestRecord : requestMap.values()) {

            consolidatedByRequest.put(
                requestRecord.Id,
                new Map<String, String>()
            );

            extractionByRequest.put(
                requestRecord.Id,
                new Map<String, Object>()
            );

            if (requestRecord.Email_Thread__c != null) {

                Id threadId = requestRecord.Email_Thread__c;

                threadIds.add(threadId);

                if (!requestIdsByThread.containsKey(threadId)) {

                    requestIdsByThread.put(
                        threadId,
                        new Set<Id>()
                    );
                }

                requestIdsByThread.get(threadId).add(
                    requestRecord.Id
                );
            }
        }

        // 4. Retrieve email messages in chronological order
        if (!threadIds.isEmpty()) {

            List<RFP_Email_Message__c> messages = [
                SELECT Id,
                       Name,
                       Email_Thread__c,
                       Extracted_JSON__c,
                       CreatedDate
                FROM RFP_Email_Message__c
                WHERE Email_Thread__c IN :threadIds
                ORDER BY CreatedDate ASC, Id ASC
            ];

            // 5. Consolidate extracted customer details
            for (RFP_Email_Message__c messageRecord : messages) {

                Set<Id> relatedRequestIds =
                    requestIdsByThread.get(
                        messageRecord.Email_Thread__c
                    );

                if (relatedRequestIds == null ||
                    relatedRequestIds.isEmpty() ||
                    String.isBlank(
                        messageRecord.Extracted_JSON__c
                    )) {

                    continue;
                }

                try {

                    Object parsedData =
                        JSON.deserializeUntyped(
                            messageRecord.Extracted_JSON__c
                        );

                    if (!(parsedData instanceof Map<String, Object>)) {
                        continue;
                    }

                    Map<String, Object> extracted =
                        (Map<String, Object>) parsedData;

                    for (Id requestId : relatedRequestIds) {

                        Map<String, String> consolidated =
                            consolidatedByRequest.get(requestId);

                        // V3.0: keep every extracted detail.
                        RFP_FieldMappingService.mergeExtraction(
                            extractionByRequest.get(requestId),
                            extracted,
                            messageRecord.Name
                        );

                        // 5.1 Extract customer details
                        Object customerData =
                            extracted.get('customer_details');

                        if (customerData instanceof Map<String, Object>) {

                            Map<String, Object> customer =
                                (Map<String, Object>) customerData;

                            putIfNotBlank(
                                consolidated,
                                'first_name',
                                customer.get('first_name')
                            );

                            putIfNotBlank(
                                consolidated,
                                'last_name',
                                customer.get('last_name')
                            );

                            /*
                             * V2.0 CHANGE:
                             *
                             * Do not consolidate the email address
                             * extracted from the email body.
                             *
                             * Requester Email will be obtained
                             * directly from the Email Thread.
                             */

                            putIfNotBlank(
                                consolidated,
                                'phone',
                                customer.get('phone')
                            );
                        }

                        // 5.2 Extract company details
                        Object companyData =
                            extracted.get('company_details');

                        if (companyData instanceof Map<String, Object>) {

                            Map<String, Object> company =
                                (Map<String, Object>) companyData;

                            putIfNotBlank(
                                consolidated,
                                'company_name',
                                company.get('company_name')
                            );

                            putIfNotBlank(
                                consolidated,
                                'address',
                                company.get('address')
                            );
                        }
                    }

                } catch (Exception ex) {

                    System.debug(
                        LoggingLevel.ERROR,
                        'Could not parse EM ' +
                        messageRecord.Id +
                        ': ' +
                        ex.getMessage()
                    );
                }
            }
        }

        // 6. Prepare RFP Request updates
        List<RFP_Request__c> requestsToUpdate =
            new List<RFP_Request__c>();

        Map<Id, List<String>> conflictsByRequest =
            new Map<Id, List<String>>();

        for (RFP_Request__c requestRecord : requestMap.values()) {

            Map<String, String> consolidated =
                consolidatedByRequest.get(requestRecord.Id);

            if (consolidated == null) {

                consolidated = new Map<String, String>();
            }

            Boolean changed = false;

            // 6.1 Update Requester First Name
            if (consolidated.containsKey('first_name') &&
                requestRecord.Requester_First_Name__c !=
                    consolidated.get('first_name')) {

                requestRecord.Requester_First_Name__c =
                    consolidated.get('first_name');

                changed = true;
            }

            // 6.2 Update Requester Last Name
            if (consolidated.containsKey('last_name') &&
                requestRecord.Requester_Last_Name__c !=
                    consolidated.get('last_name')) {

                requestRecord.Requester_Last_Name__c =
                    consolidated.get('last_name');

                changed = true;
            }

            // 6.3 Update Requester Email from original sender
            // V2.0: Use Email Thread instead of AI JSON

            String originalSenderEmail;

            if (requestRecord.Email_Thread__r != null) {

                originalSenderEmail =
                    requestRecord.Email_Thread__r.Requester_Email__c;
            }

            if (String.isNotBlank(originalSenderEmail)) {

                originalSenderEmail =
                    originalSenderEmail.trim();

                if (requestRecord.Requester_Email__c !=
                    originalSenderEmail) {

                    requestRecord.Requester_Email__c =
                        originalSenderEmail;

                    changed = true;
                }

            } else {

                System.debug(
                    LoggingLevel.WARN,
                    'Original sender email is missing for RFP Request: ' +
                    requestRecord.Id
                );
            }

            // 6.4 Update Requester Phone
            if (consolidated.containsKey('phone') &&
                requestRecord.Requester_Phone__c !=
                    consolidated.get('phone')) {

                requestRecord.Requester_Phone__c =
                    consolidated.get('phone');

                changed = true;
            }

            // 6.5 Update Company Name
            if (consolidated.containsKey('company_name') &&
                requestRecord.Company_Name__c !=
                    consolidated.get('company_name')) {

                requestRecord.Company_Name__c =
                    consolidated.get('company_name');

                changed = true;
            }

            // 6.6 Update Company Address
            if (consolidated.containsKey('address') &&
                requestRecord.Address__c !=
                    consolidated.get('address')) {

                requestRecord.Address__c =
                    consolidated.get('address');

                changed = true;
            }

            // 6.7 V3.0: remaining details and the consolidated extraction.
            // A blank never replaces an existing value.
            Map<String, Object> extraction =
                extractionByRequest.get(requestRecord.Id);

            List<String> conflicts =
                RFP_FieldMappingService.newConflicts(
                    requestRecord.AI_Response__c,
                    extraction
                );

            if (!conflicts.isEmpty()) {
                conflictsByRequest.put(requestRecord.Id, conflicts);
            }

            if (RFP_FieldMappingService.applyToRequest(
                    requestRecord,
                    extraction
                )) {

                changed = true;
            }

            // Update only when a field value has changed
            if (changed) {

                requestsToUpdate.add(requestRecord);
            }
        }

        // 7. Save RFP Request updates
        Map<Id, String> updateErrors =
            new Map<Id, String>();

        if (!requestsToUpdate.isEmpty()) {

            Database.SaveResult[] saveResults =
                Database.update(requestsToUpdate, false);

            for (Integer i = 0; i < saveResults.size(); i++) {

                if (!saveResults[i].isSuccess()) {

                    List<String> errors = new List<String>();

                    for (Database.Error err :
                        saveResults[i].getErrors()) {

                        errors.add(err.getMessage());
                    }

                    updateErrors.put(
                        requestsToUpdate[i].Id,
                        String.join(errors, '; ')
                    );
                }
            }
        }

        // 7.1 V3.0: conflicting customer details are flagged for review.
        RFP_FieldMappingService.logConflicts(conflictsByRequest);

        // 8. Prepare output for Flow
        for (ConsolidationInput input : inputs) {

            ConsolidationOutput output =
                new ConsolidationOutput();

            output.success = false;

            if (input == null ||
                input.rfpRequestId == null) {

                output.message =
                    'RFP Request ID is missing.';

            } else if (
                !requestMap.containsKey(input.rfpRequestId)
            ) {

                output.message =
                    'RFP Request was not found.';

            } else if (
                updateErrors.containsKey(input.rfpRequestId)
            ) {

                output.rfpRequestId = input.rfpRequestId;

                output.message =
                    'Customer data consolidation failed: ' +
                    updateErrors.get(input.rfpRequestId);

            } else {

                output.rfpRequestId = input.rfpRequestId;

                RFP_Request__c requestRecord =
                    requestMap.get(input.rfpRequestId);

                Map<String, String> data =
                    consolidatedByRequest.get(
                        input.rfpRequestId
                    );

                Boolean hasOriginalSender =
                    requestRecord.Email_Thread__r != null &&
                    String.isNotBlank(
                        requestRecord.Email_Thread__r.Requester_Email__c
                    );

                if (!hasOriginalSender) {

                    output.success = false;

                    output.message =
                        'Original sender email is missing from the Email Thread. Existing Requester Email was preserved.';

                } else {

                    output.success = true;

                    if (data == null || data.isEmpty()) {

                        output.message =
                            'Original sender email synchronized successfully. No usable extracted customer details were found.';

                    } else {

                        output.message =
                            'Customer and company details consolidated successfully using the original sender email.';
                    }
                }
            }

            outputs.add(output);
        }

        return outputs;
    }

    // 9. Store only valid, non-blank extracted values
    private static void putIfNotBlank(
        Map<String, String> target,
        String key,
        Object value
    ) {

        // V3.0: "N/A", "Unknown" and similar are no value either, so they
        // never replace a real value.
        String stringValue = RFP_FieldMappingService.clean(value);

        if (stringValue != null) {

            target.put(key, stringValue);
        }
    }
}