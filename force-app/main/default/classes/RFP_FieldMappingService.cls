/**
 * RFP_FieldMappingService
 *
 * 23-Dec-2026
 *
 * One place for the mapping of the AI extraction (JSON) to Salesforce fields.
 *
 *   1. mergeExtraction / applyToRequest
 *      Used by RFP_CustomerDataConsolidationService. Combines the JSON of every
 *      email of a thread into ONE consolidated JSON, stored in
 *      RFP_Request__c.AI_Response__c, and fills the RFP Request fields.
 *   2. prepareNewLeads
 *      Used by RFP_CustomerMatchingService (Rule 4) before the Lead insert.
 *   3. syncRelatedRecords
 *      Used by RFP_CustomerMatchingService after matching. Fills the MISSING
 *      fields of the open Lead, or of the Contact / Account / Opportunity when
 *      the Lead is already converted or the customer already exists.
 *   4. handleConvertedLeads
 *      Used by RFP_LeadConversionTrigger. Adds what the standard Lead field
 *      mapping cannot: shipping address, company phone, Opportunity name,
 *      description and RFP Request lookup.
 *
 * Rules:
 *   - An existing value is never replaced by null or blank.
 *   - Lead, Contact, Account and Opportunity: only blank fields are filled. The
 *     only texts that are refreshed are the ones this class generated itself
 *     (first line ends with "(auto-generated)").
 *   - A closed Opportunity and a converted Lead are never modified.
 *   - Values are validated against the field type, length and picklist values.
 *   - Field permissions of the running user are respected. The email job runs
 *     as the Automated Process user (system context), like the rest of the RFP
 *     automation.
 *   - Nothing here can break email processing or a Lead conversion: problems
 *     are written to RFP_Processing_Event__c.
 */
public inherited sharing class RFP_FieldMappingService {

    public static final String SUMMARY_MARKER =
        'RFP enquiry summary (auto-generated)';
    public static final String COMPANY_MARKER =
        'RFP company details (auto-generated)';

    private static final String GENERATED_SUFFIX = '(auto-generated)';
    private static final Integer LONG_TEXT_LIMIT = 6000;
    private static final Integer VALUE_LIMIT = 2000;
    private static final Integer MAX_CONFLICTS = 25;
    private static final String LOG_STAGE = 'Lead Creation';

    private static final List<String> SECTIONS = new List<String>{
        'customer_details', 'company_details', 'enquiry_details'
    };

    // Free text that is collected over the emails of a thread.
    private static final Set<String> ACCUMULATE_KEYS = new Set<String>{
        'description', 'request_summary', 'customer_requirements',
        'technical_specifications', 'special_instructions',
        'additional_comments'
    };

    // A different value in a later email is reported for review.
    private static final Set<String> CONFLICT_KEYS = new Set<String>{
        'first_name', 'last_name', 'full_name', 'phone', 'mobile_phone',
        'company_name', 'legal_company_name', 'website', 'company_phone',
        'gst_number', 'pan_number', 'tax_id', 'street', 'city', 'state',
        'postal_code', 'country', 'address'
    };

    private static final Set<String> EMPTY_WORDS = new Set<String>{
        'null', 'n/a', 'na', 'none', 'nil', 'unknown', 'not available',
        'not applicable', 'not specified', 'not provided', '-', '--'
    };

    // Test only: field names ("Lead.Title") the running user may not write.
    @TestVisible private static Set<String> testDeniedFields = new Set<String>();
    // Test only: treat the running user as the system (Automated Process) user.
    @TestVisible private static Boolean testSystemContext = false;

    @TestVisible private static List<String> skippedFields = new List<String>();

    private static Boolean running = false;

    // Record Id -> the fields this class changed. Only these are saved, so a
    // read-only or untouched field is never sent back to the database.
    private static Map<Id, Set<String>> changedFields =
        new Map<Id, Set<String>>();
    private static Map<String, Map<String, Schema.SObjectField>> fieldCache =
        new Map<String, Map<String, Schema.SObjectField>>();

    private class Address {
        String street;
        String city;
        String state;
        String postalCode;
        String country;

        Boolean isEmpty() {
            return street == null && city == null && state == null &&
                postalCode == null && country == null;
        }
    }

    // =====================================================================
    // 1. JSON: read, clean, merge
    // =====================================================================

    /** Reads an AI answer. Returns null when it is not a JSON object. */
    public static Map<String, Object> parse(String jsonText) {

        if (String.isBlank(jsonText)) {
            return null;
        }

        // Tolerates code fences or text around the JSON object.
        Integer startPos = jsonText.indexOf('{');
        Integer endPos = jsonText.lastIndexOf('}');

        if (startPos < 0 || endPos <= startPos) {
            return null;
        }

        try {
            Object parsed = JSON.deserializeUntyped(
                jsonText.substring(startPos, endPos + 1)
            );
            if (parsed instanceof Map<String, Object>) {
                return (Map<String, Object>) parsed;
            }
        } catch (Exception e) {
            // Not JSON: handled by the caller.
        }
        return null;
    }

    /** A usable text value, or null ("", "null", "N/A" ... are no value). */
    public static String clean(Object value) {

        if (value == null ||
            value instanceof Map<String, Object> ||
            value instanceof List<Object>) {
            return null;
        }

        String text = String.valueOf(value).trim();

        if (String.isBlank(text) || EMPTY_WORDS.contains(text.toLowerCase())) {
            return null;
        }
        return text;
    }

    /**
     * Adds the answer of one email to the consolidated data of the thread.
     * Later emails add what is missing; a blank never removes a value. A
     * different value for an identity field wins (customer correction) and is
     * listed under "conflicts" for review.
     */
    public static void mergeExtraction(
        Map<String, Object> target,
        Map<String, Object> incoming,
        String sourceLabel
    ) {
        if (target == null || incoming == null) {
            return;
        }

        List<Object> conflicts = conflictsOf(target);

        for (String sectionName : SECTIONS) {

            Object raw = incoming.get(sectionName);

            if (raw instanceof Map<String, Object>) {
                mergeSection(
                    childMap(target, sectionName),
                    (Map<String, Object>) raw,
                    sectionName,
                    sourceLabel,
                    conflicts
                );
            }
        }
    }

    private static void mergeSection(
        Map<String, Object> target,
        Map<String, Object> incoming,
        String path,
        String sourceLabel,
        List<Object> conflicts
    ) {
        for (String key : incoming.keySet()) {

            Object raw = incoming.get(key);

            if (raw instanceof Map<String, Object>) {
                mergeSection(
                    childMap(target, key),
                    (Map<String, Object>) raw,
                    path + '.' + key,
                    sourceLabel,
                    conflicts
                );
                continue;
            }

            String value = clean(raw);

            if (value == null) {
                continue;
            }

            Boolean accumulate = ACCUMULATE_KEYS.contains(key);
            value = value.left(accumulate ? LONG_TEXT_LIMIT : VALUE_LIMIT);

            String existing = clean(target.get(key));

            if (existing == null) {
                target.put(key, value);
                continue;
            }

            if (sameValue(existing, value)) {
                continue;
            }

            if (accumulate) {
                if (existing.containsIgnoreCase(value)) {
                    continue;
                }
                target.put(
                    key,
                    value.containsIgnoreCase(existing)
                        ? value
                        : (existing + '\n---\n' + value).right(LONG_TEXT_LIMIT)
                );
                continue;
            }

            if (CONFLICT_KEYS.contains(key) &&
                conflicts.size() < MAX_CONFLICTS) {

                conflicts.add(
                    path + '.' + key + ': "' + existing.abbreviate(120) +
                    '" -> "' + value.abbreviate(120) + '" (' +
                    sourceLabel + ')'
                );
            }

            target.put(key, value);
        }
    }

    private static Boolean sameValue(String a, String b) {
        String left = a.toLowerCase().replaceAll('[^a-z0-9]', '');
        String right = b.toLowerCase().replaceAll('[^a-z0-9]', '');
        if (String.isBlank(left) && String.isBlank(right)) {
            return a.equalsIgnoreCase(b);
        }
        return left == right;
    }

    private static Map<String, Object> childMap(
        Map<String, Object> parent,
        String key
    ) {
        Object existing = parent.get(key);
        if (existing instanceof Map<String, Object>) {
            return (Map<String, Object>) existing;
        }
        Map<String, Object> created = new Map<String, Object>();
        parent.put(key, created);
        return created;
    }

    private static List<Object> conflictsOf(Map<String, Object> data) {
        Object existing = data.get('conflicts');
        if (existing instanceof List<Object>) {
            return (List<Object>) existing;
        }
        List<Object> created = new List<Object>();
        data.put('conflicts', created);
        return created;
    }

    private static Map<String, Object> section(
        Map<String, Object> data,
        String name
    ) {
        Object raw = data == null ? null : data.get(name);
        return raw instanceof Map<String, Object>
            ? (Map<String, Object>) raw
            : new Map<String, Object>();
    }

    private static String val(Map<String, Object> source, String key) {
        return source == null ? null : clean(source.get(key));
    }

    private static String firstValue(String a, String b) {
        return a != null ? a : b;
    }

    // =====================================================================
    // 2. RFP Request
    // =====================================================================

    /**
     * Fills the RFP Request from the consolidated data. The record must be
     * queried with Requester_Name__c, Address__c, Packaging__c,
     * Payment_Details__c, Delivery_Terms__c, Region__c and AI_Response__c.
     * Returns true when the record changed.
     */
    public static Boolean applyToRequest(
        RFP_Request__c request,
        Map<String, Object> data
    ) {
        if (request == null || data == null) {
            return false;
        }

        Map<String, Object> customer = section(data, 'customer_details');
        Map<String, Object> company = section(data, 'company_details');
        Map<String, Object> enquiry = section(data, 'enquiry_details');

        if (customer.isEmpty() && company.isEmpty() && enquiry.isEmpty()) {
            return false;
        }

        Boolean changed = false;

        changed |= putText(
            request, 'Requester_Name__c', fullName(customer), 255);

        if (String.isBlank(request.Address__c)) {
            changed |= putText(
                request, 'Address__c',
                formatAddress(businessAddress(company)), 32768);
        }

        changed |= putText(
            request, 'Packaging__c',
            val(enquiry, 'packaging_requirements'), 255);

        changed |= putText(
            request, 'Payment_Details__c',
            val(enquiry, 'payment_terms'), 32768);

        String terms = matchTerm(
            RFP_Request__c.Delivery_Terms__c.getDescribe(),
            val(enquiry, 'incoterms')
        );
        if (terms == null) {
            terms = matchTerm(
                RFP_Request__c.Delivery_Terms__c.getDescribe(),
                val(enquiry, 'delivery_terms')
            );
        }
        changed |= putText(request, 'Delivery_Terms__c', terms, 255);

        changed |= putText(
            request, 'Region__c',
            matchPicklist(
                RFP_Request__c.Region__c.getDescribe(),
                businessAddress(company).country
            ),
            255
        );

        // The complete consolidated extraction: nothing the AI returned is
        // lost, also when there is no dedicated field for it.
        String consolidated = JSON.serializePretty(data);
        if (consolidated.length() > 32768) {
            consolidated = JSON.serialize(data);
        }
        if (consolidated.length() <= 32768) {
            changed |= putText(
                request, 'AI_Response__c', consolidated, 32768);
        } else {
            skip('RFP_Request__c.AI_Response__c', 'consolidated data too long');
        }

        return changed;
    }

    private static Boolean putText(
        SObject record,
        String fieldName,
        String value,
        Integer maxLength
    ) {
        if (String.isBlank(value)) {
            return false;
        }
        String text = value.length() > maxLength
            ? value.abbreviate(maxLength)
            : value;
        if (text == (String) record.get(fieldName)) {
            return false;
        }
        record.put(fieldName, text);
        return true;
    }

    /** Conflicts that are in the new data but were not stored before. */
    public static List<String> newConflicts(
        String previousJson,
        Map<String, Object> data
    ) {
        Set<String> known = new Set<String>();
        Map<String, Object> previous = parse(previousJson);

        if (previous != null) {
            for (Object item : conflictsOf(previous)) {
                known.add(String.valueOf(item));
            }
        }

        List<String> result = new List<String>();

        if (data != null) {
            for (Object item : conflictsOf(data)) {
                if (!known.contains(String.valueOf(item))) {
                    result.add(String.valueOf(item));
                }
            }
        }
        return result;
    }

    /** Reports conflicting customer details in the processing log. */
    public static void logConflicts(Map<Id, List<String>> conflictsByRequest) {

        List<RFP_Processing_Event__c> events =
            new List<RFP_Processing_Event__c>();

        for (Id requestId : conflictsByRequest.keySet()) {
            if (!conflictsByRequest.get(requestId).isEmpty()) {
                events.add(logEvent(
                    requestId,
                    'Skipped',
                    'REVIEW: conflicting customer details in the email ' +
                    'thread. The latest value was used.\n' +
                    String.join(conflictsByRequest.get(requestId), '\n')
                ));
            }
        }

        if (!events.isEmpty()) {
            Database.insert(events, false);
        }
    }

    // =====================================================================
    // 3. Product Enquiry helpers (used by RFP_ProductEnquiryProcessor)
    // =====================================================================

    /** "500" + "mg" -> "500 mg". A strength that has a unit is not changed. */
    public static String strengthWithUnit(String strength, Object unit) {

        String strengthUnit = clean(unit);

        if (String.isBlank(strength) || strengthUnit == null ||
            !Pattern.matches('[0-9.,\\s]+', strength)) {
            return strength;
        }
        return strength.trim() + ' ' + strengthUnit;
    }

    /** The picklist value of the field that equals the text, or null. */
    public static String picklistValue(
        Schema.SObjectField field,
        Object value
    ) {
        return matchPicklist(field.getDescribe(), clean(value));
    }

    /**
     * Adds the remaining product details of the AI answer to the
     * specification text ("Strength: ...; Packaging: ...").
     */
    public static String productSpecifications(
        String baseText,
        Map<String, Object> product
    ) {
        List<String> parts = new List<String>();

        if (String.isNotBlank(baseText)) {
            parts.add(baseText);
        }
        if (product != null) {
            addPart(parts, 'Dosage form', val(product, 'dosage_form'));
            addPart(parts, 'Pharmacopoeia', val(product, 'pharmacopoeia'));
            addPart(parts, 'Specifications', val(product, 'specifications'));
            addPart(parts, 'Required delivery',
                val(product, 'required_delivery_date'));
        }
        if (parts.isEmpty()) {
            return null;
        }
        String text = String.join(parts, '; ');
        return text.length() > 32768 ? text.abbreviate(32768) : text;
    }

    private static void addPart(List<String> parts, String label, String value) {
        if (value != null) {
            parts.add(label + ': ' + value);
        }
    }

    // =====================================================================
    // 4. New Leads (before insert)
    // =====================================================================

    /**
     * Fills the new Leads of RFP_CustomerMatchingService (Rule 4) before they
     * are inserted. leads[i] belongs to requestIds[i]. Never throws.
     */
    public static void prepareNewLeads(List<Lead> leads, List<Id> requestIds) {

        if (leads == null || requestIds == null || leads.isEmpty() ||
            leads.size() != requestIds.size()) {
            return;
        }

        try {

            Set<Id> ids = new Set<Id>(requestIds);

            Map<Id, RFP_Request__c> requests = new Map<Id, RFP_Request__c>([
                SELECT Id, Name, Subject__c, AI_Response__c, Email_Thread__c,
                       Company_Name__c
                FROM RFP_Request__c
                WHERE Id IN :ids
            ]);

            Map<Id, List<Product_Enquiry__c>> enquiries =
                enquiriesByRequest(ids);
            Map<Id, String> emailContent = emailContentByThread(requests.values());

            for (Integer i = 0; i < leads.size(); i++) {

                RFP_Request__c request = requests.get(requestIds[i]);
                Map<String, Object> data = request == null
                    ? null
                    : parse(request.AI_Response__c);

                if (data == null) {
                    continue;
                }

                mapLead(
                    leads[i],
                    request,
                    data,
                    buildSummary(request, data, enquiries.get(request.Id)),
                    emailContent.get(request.Email_Thread__c)
                );
            }

            flushSkipped(requestIds[0]);

        } catch (Exception e) {
            logProblem(requestIds[0], e);
        }
    }

    // =====================================================================
    // 5. Existing records (after matching, and at Lead conversion)
    // =====================================================================

    /**
     * Fills the missing fields of the records that belong to the RFP
     * Requests. Requests in skipLeadRequestIds had their Lead prepared by
     * prepareNewLeads in this run. Never throws.
     */
    public static void syncRelatedRecords(
        Set<Id> requestIds,
        Set<Id> skipLeadRequestIds
    ) {
        if (running || requestIds == null || requestIds.isEmpty()) {
            return;
        }

        running = true;
        Savepoint sp = Database.setSavepoint();

        try {
            process(
                requestIds,
                skipLeadRequestIds == null ? new Set<Id>() : skipLeadRequestIds
            );
        } catch (Exception e) {
            Database.rollback(sp);
            logProblem(new List<Id>(requestIds)[0], e);
        } finally {
            running = false;
        }
    }

    /**
     * Called by RFP_LeadConversionTrigger for Leads that were just converted,
     * with or without an Opportunity. Never throws.
     */
    public static void handleConvertedLeads(List<Lead> convertedLeads) {

        try {

            Set<Id> leadIds = new Set<Id>();

            for (Lead converted : convertedLeads) {
                if (converted.IsConverted) {
                    leadIds.add(converted.Id);
                }
            }

            if (leadIds.isEmpty()) {
                return;
            }

            Map<Id, RFP_Request__c> requests = new Map<Id, RFP_Request__c>([
                SELECT Id
                FROM RFP_Request__c
                WHERE Lead__c IN :leadIds
            ]);

            syncRelatedRecords(requests.keySet(), new Set<Id>());

        } catch (Exception e) {
            logProblem(convertedLeads.isEmpty() ? null : convertedLeads[0].Id, e);
        }
    }

    private static void process(Set<Id> requestIds, Set<Id> skipLeadRequestIds) {

        List<RFP_Request__c> requests = new List<RFP_Request__c>();
        Map<Id, Map<String, Object>> dataByRequest =
            new Map<Id, Map<String, Object>>();

        Set<Id> leadIds = new Set<Id>();
        Set<Id> contactIds = new Set<Id>();
        Set<Id> accountIds = new Set<Id>();
        Set<Id> opportunityIds = new Set<Id>();

        for (RFP_Request__c request : [
            SELECT Id, Name, Subject__c, AI_Response__c, Email_Thread__c,
                   Company_Name__c,
                   Lead__c, Lead__r.IsConverted, Lead__r.Company, Lead__r.Phone,
                   Lead__r.ConvertedAccountId, Lead__r.ConvertedContactId,
                   Lead__r.ConvertedOpportunityId,
                   Contact__c, Account__c, Opportunity__c
            FROM RFP_Request__c
            WHERE Id IN :requestIds
            ORDER BY CreatedDate ASC, Id ASC
        ]) {

            Map<String, Object> data = parse(request.AI_Response__c);

            if (data == null) {
                continue;
            }

            requests.add(request);
            dataByRequest.put(request.Id, data);

            Boolean converted =
                request.Lead__r != null && request.Lead__r.IsConverted;

            if (request.Lead__c != null && !converted &&
                !skipLeadRequestIds.contains(request.Id)) {
                leadIds.add(request.Lead__c);
            }

            addId(contactIds, contactIdOf(request));
            addId(accountIds, accountIdOf(request));
            addId(opportunityIds, opportunityIdOf(request));
        }

        if (requests.isEmpty()) {
            return;
        }

        Map<Id, List<Product_Enquiry__c>> enquiries =
            enquiriesByRequest(dataByRequest.keySet());
        Map<Id, String> emailContent = leadIds.isEmpty()
            ? new Map<Id, String>()
            : emailContentByThread(requests);

        Map<Id, Lead> leads = leadIds.isEmpty()
            ? new Map<Id, Lead>()
            : new Map<Id, Lead>([
                SELECT Id, Salutation, FirstName, LastName, Company, Email,
                       Title, Phone, MobilePhone, Fax, Website, Industry,
                       AnnualRevenue, NumberOfEmployees, Street, City, State,
                       PostalCode, Country, Description,
                       Latest_Email_Body__c, RFP_Request__c
                FROM Lead
                WHERE Id IN :leadIds AND IsConverted = false
            ]);

        Map<Id, Contact> contacts = contactIds.isEmpty()
            ? new Map<Id, Contact>()
            : new Map<Id, Contact>([
                SELECT Id, Salutation, FirstName, Title, Department, Phone,
                       MobilePhone, OtherPhone, Fax, MailingStreet,
                       MailingCity, MailingState, MailingPostalCode,
                       MailingCountry
                FROM Contact
                WHERE Id IN :contactIds
            ]);

        Map<Id, Account> accounts = accountIds.isEmpty()
            ? new Map<Id, Account>()
            : new Map<Id, Account>([
                SELECT Id, Name, Phone, Fax, Website, Industry, AnnualRevenue,
                       NumberOfEmployees, Description, CreatedDate,
                       BillingStreet, BillingCity, BillingState,
                       BillingPostalCode, BillingCountry,
                       ShippingStreet, ShippingCity, ShippingState,
                       ShippingPostalCode, ShippingCountry
                FROM Account
                WHERE Id IN :accountIds
            ]);

        Map<Id, Opportunity> opportunities = opportunityIds.isEmpty()
            ? new Map<Id, Opportunity>()
            : new Map<Id, Opportunity>([
                SELECT Id, Name, Description, NextStep, LeadSource,
                       RFP_Request__c, IsClosed, CreatedDate
                FROM Opportunity
                WHERE Id IN :opportunityIds
            ]);

        Map<Id, SObject> changed = new Map<Id, SObject>();
        DateTime recent = System.now().addMinutes(-2);

        for (RFP_Request__c request : requests) {

            Map<String, Object> data = dataByRequest.get(request.Id);
            String summary =
                buildSummary(request, data, enquiries.get(request.Id));

            Lead lead = leads.get(request.Lead__c);

            if (lead != null &&
                mapLead(lead, request, data, summary,
                    emailContent.get(request.Email_Thread__c))) {
                changed.put(lead.Id, lead);
            }

            Contact contact = contacts.get(contactIdOf(request));

            if (contact != null && mapContact(contact, data)) {
                changed.put(contact.Id, contact);
            }

            Account account = accounts.get(accountIdOf(request));

            if (account != null &&
                mapAccount(
                    account,
                    data,
                    account.CreatedDate >= recent,
                    request.Lead__r == null ? null : request.Lead__r.Phone
                )) {
                changed.put(account.Id, account);
            }

            Opportunity opportunity =
                opportunities.get(opportunityIdOf(request));

            if (opportunity != null &&
                mapOpportunity(
                    opportunity,
                    request,
                    data,
                    summary,
                    enquiries.get(request.Id),
                    opportunity.CreatedDate >= recent
                )) {
                changed.put(opportunity.Id, opportunity);
            }
        }

        save(changed.values());
        flushSkipped(requests[0].Id);
    }

    private static void addId(Set<Id> ids, Id value) {
        if (value != null) {
            ids.add(value);
        }
    }

    private static Id contactIdOf(RFP_Request__c request) {
        return request.Contact__c != null
            ? request.Contact__c
            : (request.Lead__r == null
                ? null
                : request.Lead__r.ConvertedContactId);
    }

    private static Id accountIdOf(RFP_Request__c request) {
        return request.Account__c != null
            ? request.Account__c
            : (request.Lead__r == null
                ? null
                : request.Lead__r.ConvertedAccountId);
    }

    private static Id opportunityIdOf(RFP_Request__c request) {
        return request.Opportunity__c != null
            ? request.Opportunity__c
            : (request.Lead__r == null
                ? null
                : request.Lead__r.ConvertedOpportunityId);
    }

    private static void save(List<SObject> records) {

        if (records.isEmpty()) {
            return;
        }

        // One DML statement per object type.
        Map<String, List<SObject>> byType = new Map<String, List<SObject>>();

        for (SObject record : records) {

            Set<String> fieldNames = changedFields.get(record.Id);

            if (fieldNames == null || fieldNames.isEmpty()) {
                continue;
            }

            SObject row = record.getSObjectType().newSObject(record.Id);

            for (String fieldName : fieldNames) {
                row.put(fieldName, record.get(fieldName));
            }

            String typeName = String.valueOf(record.getSObjectType());
            if (!byType.containsKey(typeName)) {
                byType.put(typeName, new List<SObject>());
            }
            byType.get(typeName).add(row);
        }

        changedFields.clear();

        List<RFP_Processing_Event__c> failures =
            new List<RFP_Processing_Event__c>();

        for (String typeName : byType.keySet()) {

            List<SObject> rows = byType.get(typeName);
            Database.SaveResult[] results = Database.update(rows, false);

            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    failures.add(logEvent(
                        rows[i].Id,
                        'Failed',
                        'RFP field mapping could not update ' + typeName +
                        ': ' + results[i].getErrors()[0].getMessage()
                    ));
                }
            }
        }

        if (!failures.isEmpty()) {
            Database.insert(failures, false);
        }
    }

    // =====================================================================
    // 6. Object mappings
    // =====================================================================

    private static Boolean mapLead(
        Lead lead,
        RFP_Request__c request,
        Map<String, Object> data,
        String summary,
        String emailContent
    ) {
        Map<String, Object> customer = section(data, 'customer_details');
        Map<String, Object> company = section(data, 'company_details');

        Boolean changed = false;

        if (lead.Id != null) {

            // The name is only replaced when the Lead still has the mailbox
            // name it got because the first email had no customer name.
            List<String> name = nameParts(customer);

            Boolean mailboxName =
                String.isBlank(lead.FirstName) &&
                String.isNotBlank(lead.Email) &&
                String.isNotBlank(lead.LastName) &&
                lead.LastName.equalsIgnoreCase(
                    lead.Email.substringBefore('@').left(80));

            if (name[1] != null && mailboxName) {
                changed |= fill(lead, 'LastName', name[1], true);
                changed |= fill(lead, 'FirstName', name[0], true);
            } else if (name[0] != null && name[1] != null &&
                name[1].equalsIgnoreCase(lead.LastName)) {
                changed |= fill(lead, 'FirstName', name[0], false);
            }

            // Same for a Company that was derived from the email address.
            String companyName = firstValue(
                val(company, 'company_name'),
                val(company, 'legal_company_name')
            );

            if (companyName != null && lead.Company != null &&
                lead.Company == RFP_CustomerMatchingService.getLeadCompany(
                    lead.Email)) {
                changed |= fill(lead, 'Company', companyName, true);
            }
        }

        changed |= fill(lead, 'Salutation', val(customer, 'salutation'), false);
        changed |= fill(lead, 'Title', val(customer, 'designation'), false);
        changed |= fill(lead, 'Phone',
            firstValue(val(customer, 'phone'), val(company, 'company_phone')),
            false);
        changed |= fill(lead, 'MobilePhone',
            val(customer, 'mobile_phone'), false);
        changed |= fill(lead, 'Fax',
            firstValue(val(customer, 'fax'), val(company, 'fax')), false);
        changed |= fill(lead, 'Website', val(company, 'website'), false);
        changed |= fill(lead, 'Industry', val(company, 'industry'), false);
        changed |= fill(lead, 'AnnualRevenue',
            val(company, 'annual_revenue'), false);
        changed |= fill(lead, 'NumberOfEmployees',
            val(company, 'number_of_employees'), false);
        changed |= fillAddress(lead, '', businessAddress(company));
        changed |= fill(lead, 'RFP_Request__c', request.Id, false);
        changed |= fillGenerated(lead, 'Description', summary);
        changed |= fill(lead, 'Latest_Email_Body__c', emailContent, true);

        return changed;
    }

    private static Boolean mapContact(Contact contact, Map<String, Object> data) {

        Map<String, Object> customer = section(data, 'customer_details');
        Map<String, Object> company = section(data, 'company_details');
        List<String> name = nameParts(customer);

        Boolean changed = false;

        changed |= fill(contact, 'Salutation',
            val(customer, 'salutation'), false);
        changed |= fill(contact, 'FirstName', name[0], false);
        changed |= fill(contact, 'Title', val(customer, 'designation'), false);
        changed |= fill(contact, 'Department',
            val(customer, 'department'), false);
        changed |= fill(contact, 'Phone', val(customer, 'phone'), false);
        changed |= fill(contact, 'MobilePhone',
            val(customer, 'mobile_phone'), false);
        changed |= fill(contact, 'OtherPhone',
            val(customer, 'alternate_phone'), false);
        changed |= fill(contact, 'Fax', val(customer, 'fax'), false);
        changed |= fillAddress(contact, 'Mailing', businessAddress(company));

        return changed;
    }

    private static Boolean mapAccount(
        Account account,
        Map<String, Object> data,
        Boolean justCreated,
        String personalPhone
    ) {
        Map<String, Object> company = section(data, 'company_details');

        Boolean changed = false;

        // The standard conversion copies the person's phone of the Lead to the
        // new Account. The company phone, when the customer gave one, belongs
        // there instead.
        String companyPhone = val(company, 'company_phone');

        if (companyPhone != null) {
            Boolean personalCopy = justCreated &&
                String.isNotBlank(personalPhone) &&
                account.Phone == personalPhone &&
                !sameValue(companyPhone, personalPhone);
            changed |= fill(account, 'Phone', companyPhone, personalCopy);
        }

        changed |= fill(account, 'Fax', val(company, 'fax'), false);
        changed |= fill(account, 'Website', val(company, 'website'), false);
        changed |= fill(account, 'Industry', val(company, 'industry'), false);
        changed |= fill(account, 'AnnualRevenue',
            val(company, 'annual_revenue'), false);
        changed |= fill(account, 'NumberOfEmployees',
            val(company, 'number_of_employees'), false);

        Address billing = addressOf(company.get('billing_address'));
        changed |= fillAddress(
            account,
            'Billing',
            billing.isEmpty() ? businessAddress(company) : billing
        );

        // Shipping is only filled when the customer gave a shipping address;
        // it is never assumed to be the billing address.
        changed |= fillAddress(
            account, 'Shipping', addressOf(company.get('shipping_address')));

        changed |= fillGenerated(account, 'Description', companyNotes(company));

        return changed;
    }

    private static Boolean mapOpportunity(
        Opportunity opportunity,
        RFP_Request__c request,
        Map<String, Object> data,
        String summary,
        List<Product_Enquiry__c> enquiries,
        Boolean justCreated
    ) {
        if (opportunity.IsClosed) {
            return false;
        }

        Map<String, Object> enquiry = section(data, 'enquiry_details');
        Boolean changed = false;

        if (opportunity.RFP_Request__c == null) {

            changed |= fill(opportunity, 'RFP_Request__c', request.Id, false);

            if (justCreated) {
                changed |= fill(opportunity, 'LeadSource', 'RFP', false);
            }
        }

        // Only an Opportunity that belongs to this RFP Request gets its text.
        if (opportunity.RFP_Request__c == request.Id) {

            changed |= fillGenerated(opportunity, 'Description', summary);

            String due = val(enquiry, 'quotation_due_date');
            if (due != null) {
                changed |= fill(opportunity, 'NextStep',
                    'Send quotation by ' + due, false);
            }
        }

        // "<Company>-" is the name the Convert dialog proposes. A name the
        // user typed, or one given by the RFP automation, is kept.
        String companyName = firstValue(
            request.Lead__r == null ? null : request.Lead__r.Company,
            request.Company_Name__c
        );

        if (companyName != null && opportunity.Name != null) {

            String current = opportunity.Name.trim();

            if (current.equalsIgnoreCase(companyName) ||
                current.equalsIgnoreCase(companyName + '-') ||
                current.equalsIgnoreCase(companyName + ' -')) {

                String topic = requestTopic(request, enquiry, enquiries);

                if (topic != null) {
                    changed |= fill(opportunity, 'Name',
                        (companyName + ' - ' + topic).abbreviate(120), true);
                }
            }
        }

        return changed;
    }

    private static String requestTopic(
        RFP_Request__c request,
        Map<String, Object> enquiry,
        List<Product_Enquiry__c> enquiries
    ) {
        String subject = firstValue(
            clean(request.Subject__c), val(enquiry, 'subject'));

        if (subject != null) {
            subject = subject
                .replaceAll('(?i)^((re|fw|fwd)\\s*:\\s*)+', '')
                .trim();
            if (String.isNotBlank(subject)) {
                return subject;
            }
        }

        if (enquiries != null && !enquiries.isEmpty() &&
            String.isNotBlank(enquiries[0].Product_Name_Raw__c)) {

            return enquiries[0].Product_Name_Raw__c +
                (enquiries.size() > 1
                    ? ' and ' + (enquiries.size() - 1) + ' more'
                    : '') +
                ' Requirement';
        }
        return null;
    }

    // =====================================================================
    // 7. Names and addresses
    // =====================================================================

    /** [first name, last name] of the customer; either can be null. */
    private static List<String> nameParts(Map<String, Object> customer) {

        String first = val(customer, 'first_name');
        String last = val(customer, 'last_name');
        String full = val(customer, 'full_name');

        if (last == null && full != null) {

            List<String> parts = full.split('\\s+');

            if (parts.size() > 1) {
                if (first == null) {
                    first = parts[0];
                }
                parts.remove(0);
                last = String.join(parts, ' ');
            } else if (first == null) {
                last = parts[0];
            }
        }
        return new List<String>{ first, last };
    }

    private static String fullName(Map<String, Object> customer) {

        String full = val(customer, 'full_name');

        if (full != null) {
            return full;
        }

        List<String> parts = new List<String>();
        for (String key : new List<String>{
            'first_name', 'middle_name', 'last_name' }) {
            if (val(customer, key) != null) {
                parts.add(val(customer, key));
            }
        }
        return parts.isEmpty() ? null : String.join(parts, ' ');
    }

    /** The company's address; a free-text address goes to the street. */
    private static Address businessAddress(Map<String, Object> company) {

        Address result = addressOf(company.get('business_address'));

        if (result.isEmpty()) {
            result = addressOf(company);
        }

        if (result.street == null && result.city == null &&
            result.state == null && result.postalCode == null) {
            result.street = val(company, 'address');
        }
        return result;
    }

    private static Address addressOf(Object raw) {

        Address result = new Address();

        if (raw instanceof Map<String, Object>) {
            Map<String, Object> source = (Map<String, Object>) raw;
            result.street = val(source, 'street');
            result.city = val(source, 'city');
            result.state = val(source, 'state');
            result.postalCode = val(source, 'postal_code');
            result.country = val(source, 'country');
        } else {
            result.street = clean(raw);
        }
        return result;
    }

    private static String formatAddress(Address address) {

        List<String> parts = new List<String>();

        for (String part : new List<String>{
            address.street, address.city, address.state,
            address.postalCode, address.country }) {
            if (part != null) {
                parts.add(part);
            }
        }
        return parts.isEmpty() ? null : String.join(parts, ', ');
    }

    // An address is only filled as a whole, so two addresses never get mixed.
    private static Boolean fillAddress(
        SObject record,
        String prefix,
        Address address
    ) {
        if (address == null || address.isEmpty()) {
            return false;
        }

        for (String part : new List<String>{
            'Street', 'City', 'State', 'PostalCode', 'Country' }) {
            Object current = record.get(prefix + part);
            if (current != null && String.isNotBlank(String.valueOf(current))) {
                return false;
            }
        }

        Boolean changed = false;
        changed |= fill(record, prefix + 'Street', address.street, false);
        changed |= fill(record, prefix + 'City', address.city, false);
        changed |= fill(record, prefix + 'State', address.state, false);
        changed |= fill(record, prefix + 'PostalCode', address.postalCode, false);
        changed |= fill(record, prefix + 'Country', address.country, false);
        return changed;
    }

    // =====================================================================
    // 8. Generated texts
    // =====================================================================

    @TestVisible
    private static String buildSummary(
        RFP_Request__c request,
        Map<String, Object> data,
        List<Product_Enquiry__c> enquiries
    ) {
        Map<String, Object> customer = section(data, 'customer_details');
        Map<String, Object> company = section(data, 'company_details');
        Map<String, Object> enquiry = section(data, 'enquiry_details');

        List<String> lines = new List<String>{ SUMMARY_MARKER };

        addLine(lines, 'RFP Request', request == null ? null : request.Name);
        addLine(lines, 'Subject', firstValue(
            request == null ? null : clean(request.Subject__c),
            val(enquiry, 'subject')));
        addLine(lines, 'Request type', firstValue(
            val(enquiry, 'request_type'), val(enquiry, 'enquiry_type')));
        addLine(lines, 'Summary', firstValue(
            val(enquiry, 'request_summary'), val(enquiry, 'description')));
        addLine(lines, 'Customer requirements',
            val(enquiry, 'customer_requirements'));

        if (enquiries != null && !enquiries.isEmpty()) {

            lines.add('');
            lines.add('Requested products:');

            Integer position = 0;

            for (Product_Enquiry__c pe : enquiries) {

                position++;

                List<String> parts = new List<String>{
                    position + '. ' + firstValue(
                        clean(pe.Product_Name_Raw__c), 'Product')
                };

                if (pe.Quantity__c != null) {
                    parts.add('Quantity: ' +
                        pe.Quantity__c.stripTrailingZeros().toPlainString() +
                        (String.isBlank(pe.Unit_Raw__c)
                            ? ''
                            : ' ' + pe.Unit_Raw__c));
                }
                addPart(parts, 'Strength', clean(pe.Strength__c));
                addPart(parts, 'Packaging', clean(pe.Packaging__c));
                addPart(parts, 'CAS', clean(pe.CAS_No__c));
                addPart(parts, 'Pharmacopoeia', clean(pe.Pharmacopoeia__c));

                lines.add(String.join(parts, ' | '));
            }
            lines.add('');
        }

        addLine(lines, 'Packaging requirements',
            val(enquiry, 'packaging_requirements'));
        addLine(lines, 'Delivery location', val(enquiry, 'delivery_location'));
        addLine(lines, 'Expected delivery date',
            val(enquiry, 'expected_delivery_date'));
        addLine(lines, 'Delivery terms', val(enquiry, 'delivery_terms'));
        addLine(lines, 'Incoterms', val(enquiry, 'incoterms'));
        addLine(lines, 'Quotation requested by',
            val(enquiry, 'quotation_due_date'));
        addLine(lines, 'Payment terms', val(enquiry, 'payment_terms'));
        addLine(lines, 'Budget stated by customer (not confirmed)',
            joinValues(val(enquiry, 'expected_budget'),
                val(enquiry, 'currency')));
        addLine(lines, 'Technical specifications',
            val(enquiry, 'technical_specifications'));
        addLine(lines, 'Special instructions',
            val(enquiry, 'special_instructions'));
        addLine(lines, 'NDA', val(enquiry, 'nda_required'));
        addLine(lines, 'Customer reference',
            val(enquiry, 'customer_reference_number'));
        addLine(lines, 'Purchase order', val(enquiry, 'purchase_order_number'));
        addLine(lines, 'Additional comments',
            val(enquiry, 'additional_comments'));

        // Details that have no field of their own on the Lead.
        addLine(lines, 'Department', val(customer, 'department'));
        addLine(lines, 'Alternate phone', val(customer, 'alternate_phone'));
        addLine(lines, 'Middle name', val(customer, 'middle_name'));
        addLine(lines, 'Industry (as stated)', val(company, 'industry'));
        addLine(lines, 'GST number', val(company, 'gst_number'));
        addLine(lines, 'PAN number', val(company, 'pan_number'));
        addLine(lines, 'Tax identification number', val(company, 'tax_id'));

        Address shipping = addressOf(company.get('shipping_address'));
        addLine(lines, 'Shipping address', formatAddress(shipping));

        List<Object> conflicts = conflictsOf(data);

        if (!conflicts.isEmpty()) {
            lines.add('');
            lines.add('Conflicting details to review (latest value used):');
            for (Object conflict : conflicts) {
                lines.add('- ' + String.valueOf(conflict));
            }
        }

        // Only the marker and the request name: nothing worth writing.
        if (lines.size() <= 2) {
            return null;
        }

        String text = String.join(lines, '\n');
        return text.length() > 32000 ? text.abbreviate(32000) : text;
    }

    private static String companyNotes(Map<String, Object> company) {

        List<String> lines = new List<String>{ COMPANY_MARKER };

        addLine(lines, 'Legal company name', val(company, 'legal_company_name'));
        addLine(lines, 'GST number', val(company, 'gst_number'));
        addLine(lines, 'PAN number', val(company, 'pan_number'));
        addLine(lines, 'Tax identification number', val(company, 'tax_id'));

        return lines.size() == 1 ? null : String.join(lines, '\n');
    }

    private static void addLine(List<String> lines, String label, String value) {
        if (value != null) {
            lines.add(label + ': ' + value);
        }
    }

    private static String joinValues(String a, String b) {
        if (a == null) {
            return null;
        }
        return b == null || a.containsIgnoreCase(b) ? a : a + ' ' + b;
    }

    // =====================================================================
    // 9. Bulk queries
    // =====================================================================

    private static Map<Id, List<Product_Enquiry__c>> enquiriesByRequest(
        Set<Id> requestIds
    ) {
        Map<Id, List<Product_Enquiry__c>> result =
            new Map<Id, List<Product_Enquiry__c>>();

        for (Product_Enquiry__c pe : [
            SELECT Id, RFP_Request__c, Product_Name_Raw__c, Strength__c,
                   Quantity__c, Unit_Raw__c, Packaging__c, CAS_No__c,
                   Pharmacopoeia__c
            FROM Product_Enquiry__c
            WHERE RFP_Request__c IN :requestIds
            ORDER BY CreatedDate ASC, Id ASC
            LIMIT 2000
        ]) {
            if (!result.containsKey(pe.RFP_Request__c)) {
                result.put(pe.RFP_Request__c, new List<Product_Enquiry__c>());
            }
            result.get(pe.RFP_Request__c).add(pe);
        }
        return result;
    }

    /** The customer's emails of each thread, oldest first, as one text. */
    private static Map<Id, String> emailContentByThread(
        List<RFP_Request__c> requests
    ) {
        Set<Id> threadIds = new Set<Id>();

        for (RFP_Request__c request : requests) {
            addId(threadIds, request.Email_Thread__c);
        }

        Map<Id, String> result = new Map<Id, String>();

        if (threadIds.isEmpty()) {
            return result;
        }

        for (RFP_Email_Message__c message : [
            SELECT Email_Thread__c, From_Address__c, Subject__c, Sent_At__c,
                   CreatedDate, Cleaned_Body__c, Body_Text__c
            FROM RFP_Email_Message__c
            WHERE Email_Thread__c IN :threadIds
            AND Direction__c != 'Outbound'
            ORDER BY CreatedDate ASC, Id ASC
            LIMIT 200
        ]) {

            String body = String.isNotBlank(message.Cleaned_Body__c)
                ? message.Cleaned_Body__c
                : message.Body_Text__c;

            if (String.isBlank(body)) {
                continue;
            }

            DateTime sent = message.Sent_At__c != null
                ? message.Sent_At__c
                : message.CreatedDate;

            String entry = '--- ' + sent.formatGmt('yyyy-MM-dd HH:mm') +
                ' GMT | ' + message.From_Address__c + ' | ' +
                message.Subject__c + ' ---\n' + body.trim();

            String existing = result.get(message.Email_Thread__c);

            result.put(
                message.Email_Thread__c,
                (existing == null ? entry : existing + '\n\n' + entry)
                    .right(32000)
            );
        }
        return result;
    }

    // =====================================================================
    // 10. Field writer: permission, type, length and picklist checks
    // =====================================================================

    /**
     * Writes a value to a field. Without overwrite only a blank field is
     * filled. Returns true when the record changed.
     */
    private static Boolean fill(
        SObject record,
        String fieldName,
        Object rawValue,
        Boolean overwrite
    ) {
        if (rawValue == null) {
            return false;
        }

        String label =
            String.valueOf(record.getSObjectType()) + '.' + fieldName;
        Schema.DescribeFieldResult field = describeField(record, fieldName);

        if (field == null) {
            skip(label, 'field is not available in this org');
            return false;
        }

        Object current = record.get(fieldName);

        if (!overwrite && current != null &&
            String.isNotBlank(String.valueOf(current))) {
            return false;
        }

        if (!isWritable(field, record.Id == null, label)) {
            skip(label, 'no permission to write the field');
            return false;
        }

        Object value = toFieldValue(field, rawValue);

        if (value == null) {
            skip(label, 'value does not fit the field: ' +
                String.valueOf(rawValue).abbreviate(80));
            return false;
        }

        if (current == value) {
            return false;
        }

        record.put(fieldName, value);

        if (record.Id != null) {
            if (!changedFields.containsKey(record.Id)) {
                changedFields.put(record.Id, new Set<String>());
            }
            changedFields.get(record.Id).add(fieldName);
        }
        return true;
    }

    /** Fills a blank text, or refreshes a text this class wrote before. */
    private static Boolean fillGenerated(
        SObject record,
        String fieldName,
        String text
    ) {
        if (String.isBlank(text)) {
            return false;
        }

        String current = (String) record.get(fieldName);

        if (String.isBlank(current)) {
            return fill(record, fieldName, text, false);
        }

        Boolean generated = current
            .substringBefore('\n')
            .trim()
            .endsWith(GENERATED_SUFFIX);

        return generated && current != text
            ? fill(record, fieldName, text, true)
            : false;
    }

    private static Schema.DescribeFieldResult describeField(
        SObject record,
        String fieldName
    ) {
        String typeName = String.valueOf(record.getSObjectType());

        if (!fieldCache.containsKey(typeName)) {
            fieldCache.put(
                typeName,
                record.getSObjectType().getDescribe().fields.getMap()
            );
        }

        Schema.SObjectField field =
            fieldCache.get(typeName).get(fieldName.toLowerCase());

        return field == null ? null : field.getDescribe();
    }

    private static Boolean isWritable(
        Schema.DescribeFieldResult field,
        Boolean isNew,
        String label
    ) {
        if (Test.isRunningTest() && testDeniedFields.contains(label)) {
            return false;
        }

        // Formula, roll-up and auto-number fields are never written.
        if (field.isCalculated() || field.isAutoNumber()) {
            return false;
        }

        // The email job runs as the Automated Process user: system context,
        // like the rest of the RFP automation.
        if (isSystemContext()) {
            return true;
        }

        return isNew ? field.isCreateable() : field.isUpdateable();
    }

    private static Boolean isSystemContext() {
        return (Test.isRunningTest() && testSystemContext) ||
            UserInfo.getUserType() == 'AutomatedProcess';
    }

    /** The value in the type of the field, or null when it does not fit. */
    private static Object toFieldValue(
        Schema.DescribeFieldResult field,
        Object rawValue
    ) {
        Schema.DisplayType fieldType = field.getType();

        if (fieldType == Schema.DisplayType.REFERENCE) {
            if (rawValue instanceof Id) {
                return rawValue;
            }
            return null;
        }

        String text = clean(rawValue);

        if (text == null) {
            return null;
        }

        if (fieldType == Schema.DisplayType.PICKLIST) {
            return matchPicklist(field, text);
        }

        if (fieldType == Schema.DisplayType.CURRENCY ||
            fieldType == Schema.DisplayType.DOUBLE) {
            return toDecimal(text);
        }

        if (fieldType == Schema.DisplayType.INTEGER) {
            Decimal numberValue = toDecimal(text);
            if (numberValue == null || numberValue > 2147483647) {
                return null;
            }
            return numberValue.intValue();
        }

        if (fieldType == Schema.DisplayType.PHONE ||
            fieldType == Schema.DisplayType.URL ||
            fieldType == Schema.DisplayType.STRING ||
            fieldType == Schema.DisplayType.TEXTAREA) {

            Integer maxLength = field.getLength();

            if (maxLength == null || maxLength <= 0 ||
                text.length() <= maxLength) {
                return text;
            }
            return maxLength > 3 ? text.abbreviate(maxLength) : text.left(maxLength);
        }

        return null;
    }

    /**
     * A plain number, or null. Ranges ("200-500") and scaled amounts
     * ("5 lakh", "2 million") are not guessed; they stay in the summary.
     */
    @TestVisible
    private static Decimal toDecimal(String text) {

        String lower = text.toLowerCase();

        if (Pattern.compile('[0-9]\\s*(-|–|to)\\s*[0-9]').matcher(lower).find() ||
            Pattern.compile(
                '(million|billion|lakh|lac|crore|thousand|\\bmn\\b|\\bbn\\b|\\bcr\\b|[0-9]\\s*[kmb]\\b)'
            ).matcher(lower).find()) {
            return null;
        }

        String digits = lower.replaceAll('[^0-9.]', '');

        if (String.isBlank(digits) || digits.countMatches('.') > 1 ||
            digits == '.') {
            return null;
        }

        try {
            return Decimal.valueOf(digits);
        } catch (Exception e) {
            return null;
        }
    }

    /** The active picklist value that equals the text ("Mr" = "Mr."). */
    private static String matchPicklist(
        Schema.DescribeFieldResult field,
        String text
    ) {
        if (text == null) {
            return null;
        }

        String wanted = text.toLowerCase().replaceAll('[^a-z0-9]', '');

        if (String.isBlank(wanted)) {
            return null;
        }

        for (Schema.PicklistEntry entry : field.getPicklistValues()) {
            if (entry.isActive() &&
                entry.getValue().toLowerCase()
                    .replaceAll('[^a-z0-9]', '') == wanted) {
                return entry.getValue();
            }
        }
        return null;
    }

    /** Like matchPicklist, and also "FOB Mumbai" -> "FOB". */
    private static String matchTerm(
        Schema.DescribeFieldResult field,
        String text
    ) {
        String exact = matchPicklist(field, text);

        if (exact != null || text == null) {
            return exact;
        }

        for (Schema.PicklistEntry entry : field.getPicklistValues()) {
            if (entry.isActive() &&
                text.toLowerCase().startsWith(
                    entry.getValue().toLowerCase() + ' ')) {
                return entry.getValue();
            }
        }
        return null;
    }

    // =====================================================================
    // 11. Processing log
    // =====================================================================

    private static void skip(String label, String reason) {
        String entry = label + ': ' + reason;
        if (!skippedFields.contains(entry)) {
            skippedFields.add(entry);
        }
    }

    // Values that could not be written are reported, never silently dropped.
    // They also remain in RFP_Request__c.AI_Response__c.
    private static void flushSkipped(Id relatedId) {

        if (skippedFields.isEmpty()) {
            return;
        }

        String message =
            'RFP field mapping skipped these fields (the values remain in ' +
            'the AI Response of the RFP Request):\n' +
            String.join(skippedFields, '\n');

        if (!Test.isRunningTest()) {
            skippedFields.clear();
        }

        Database.insert(logEvent(relatedId, 'Skipped', message), false);
    }

    private static void logProblem(Id relatedId, Exception e) {
        Database.insert(
            logEvent(
                relatedId,
                'Failed',
                'RFP field mapping failed: ' + e.getTypeName() + ': ' +
                e.getMessage() + '\n' + e.getStackTraceString()
            ),
            false
        );
    }

    private static RFP_Processing_Event__c logEvent(
        Id relatedId,
        String status,
        String message
    ) {
        return new RFP_Processing_Event__c(
            Correlation_Id__c = 'MAP-' + (relatedId == null
                ? 'UNKNOWN'
                : String.valueOf(relatedId)),
            Stage__c = LOG_STAGE,
            Status__c = status,
            Related_Record_Id__c = relatedId,
            Message__c = message.left(32768),
            Started_At__c = System.now(),
            Attempt__c = 1
        );
    }
}