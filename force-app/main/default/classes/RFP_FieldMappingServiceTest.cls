/**
 * Field mapping of the AI extraction to RFP Request, Lead, Contact, Account,
 * Opportunity and Product Enquiry (RFP_FieldMappingService and its callers).
 *
 * The AI call cannot run in tests, so receive() starts from the AI answer and
 * runs the same steps, in the same order, as RFP_Email_Extraction_Flow.
 * All data is created here; no existing record is read or changed.
 */
@IsTest
private class RFP_FieldMappingServiceTest {

    private static Integer counter = 0;

    private class Received {
        Id threadId;
        Id requestId;
        Id messageId;
    }

    // ---------- helpers ----------

    private static Map<String, Object> answer(
        Map<String, Object> customer,
        Map<String, Object> company,
        Map<String, Object> enquiry,
        List<Object> products
    ) {
        Map<String, Object> enquiryDetails = new Map<String, Object>{
            'enquiry_type' => 'RFP', 'subject' => 'Zq API requirement',
            'description' => null
        };
        if (enquiry != null) {
            enquiryDetails.putAll(enquiry);
        }
        return new Map<String, Object>{
            'customer_details' => customer == null
                ? new Map<String, Object>() : customer,
            'company_details' => company == null
                ? new Map<String, Object>() : company,
            'enquiry_details' => enquiryDetails,
            'products' => products == null ? new List<Object>() : products
        };
    }

    private static Map<String, Object> fullCustomer() {
        return new Map<String, Object>{
            'salutation' => 'Dr', 'first_name' => 'Ananya',
            'middle_name' => 'K', 'last_name' => 'Zqsharma',
            'full_name' => 'Ananya K Zqsharma',
            'email' => 'someone.else@zq-other.example.com',
            'phone' => '+91 40 5550 1111',
            'mobile_phone' => '+91 98 5550 3333',
            'alternate_phone' => '+91 40 5550 4444',
            'designation' => 'Procurement Executive',
            'department' => 'Procurement', 'fax' => '+91 40 5550 5555'
        };
    }

    private static Map<String, Object> fullCompany() {
        return new Map<String, Object>{
            'company_name' => 'Zq Zentrova Lifesciences Pvt Ltd',
            'legal_company_name' => 'Zq Zentrova Lifesciences Private Limited',
            'website' => 'www.zq-zentrova.example.com',
            'industry' => firstIndustry(),
            'company_phone' => '+91 40 5550 2222',
            'address' => 'Plot 42, Phase II, Baddi, Himachal Pradesh 173205, India',
            'street' => 'Plot 42, Phase II', 'city' => 'Baddi',
            'state' => 'Himachal Pradesh', 'postal_code' => '173205',
            'country' => 'India',
            'shipping_address' => new Map<String, Object>{
                'street' => 'Warehouse 7', 'city' => 'Zq Ship City',
                'state' => 'Punjab', 'postal_code' => '140001',
                'country' => 'India'
            },
            'annual_revenue' => '1,250,000', 'number_of_employees' => '350',
            'gst_number' => '02ABCDE1234F1Z5', 'pan_number' => 'ABCDE1234F',
            'tax_id' => null
        };
    }

    private static Map<String, Object> fullEnquiry() {
        return new Map<String, Object>{
            'request_type' => 'Request for Quotation',
            'request_summary' => 'Quotation for two API products.',
            'customer_requirements' => 'COA and SDS for each product.',
            'expected_budget' => 'INR 5,00,000', 'currency' => 'INR',
            'quotation_due_date' => '2027-01-08',
            'expected_delivery_date' => 'within 30 days',
            'delivery_location' => 'Baddi',
            'payment_terms' => '30 days from invoice',
            'delivery_terms' => 'Door delivery',
            'incoterms' => 'FOB Nhava Sheva',
            'packaging_requirements' => '25 kg HDPE drums',
            'nda_required' => 'Yes',
            'technical_specifications' => 'Purity above 99 percent',
            'special_instructions' => 'Call before dispatch',
            'customer_reference_number' => 'ZQ-REF-77',
            'purchase_order_number' => null,
            'additional_comments' => null
        };
    }

    private static Map<String, Object> product(String name, Decimal quantity) {
        return new Map<String, Object>{
            'product_name' => name, 'raw_product_name' => name + ' USP',
            'cas_number' => '87120-72-7', 'strength' => '500',
            'strength_unit' => 'mg', 'dosage_form' => 'Powder',
            'quantity' => quantity, 'unit_of_measurement' => 'kg',
            'pharmacopoeia' => 'USP', 'specifications' => 'Export quality',
            'packaging' => '25 kg drum', 'required_delivery_date' => null,
            'source' => 'Attachment'
        };
    }

    // Own method: a local variable named "lead" would hide Lead.Salutation.
    private static String expectedSalutation(String text) {
        return RFP_FieldMappingService.picklistValue(Lead.Salutation, text);
    }

    private static String firstIndustry() {
        for (Schema.PicklistEntry entry :
            Lead.Industry.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                return entry.getValue();
            }
        }
        return null;
    }

    private static RFP_Email_Thread__c insertThread(String email) {
        counter++;
        RFP_Email_Thread__c t = new RFP_Email_Thread__c(
            Thread_Key__c = 'ZQMAP:' + counter,
            Normalized_Subject__c = 'zq map ' + counter,
            Requester_Email__c = email,
            First_Message_At__c = System.now(),
            Last_Message_At__c = System.now()
        );
        insert t;
        return t;
    }

    private static RFP_Email_Message__c insertMessage(
        Id threadId, String email, String json, String body
    ) {
        counter++;
        RFP_Email_Message__c m = new RFP_Email_Message__c(
            Email_Thread__c = threadId,
            Message_Id__c = '<zq-map-' + counter + '@example.com>',
            Direction__c = 'Inbound', From_Address__c = email,
            Subject__c = 'RFQ', Body_Text__c = body,
            Processing_Status__c = 'Processed', Extracted_JSON__c = json
        );
        insert m;
        return m;
    }

    private static void consolidate(List<Id> requestIds) {
        List<RFP_CustomerDataConsolidationService.ConsolidationInput> inputs =
            new List<RFP_CustomerDataConsolidationService.ConsolidationInput>();
        for (Id requestId : requestIds) {
            RFP_CustomerDataConsolidationService.ConsolidationInput c =
                new RFP_CustomerDataConsolidationService.ConsolidationInput();
            c.rfpRequestId = requestId;
            inputs.add(c);
        }
        RFP_CustomerDataConsolidationService.consolidate(inputs);
    }

    private static Received receive(
        Received earlier, String email, Map<String, Object> data, String body
    ) {
        Received r = new Received();

        if (earlier == null) {
            r.threadId = insertThread(email).Id;
            RFP_Request__c request =
                new RFP_Request__c(Email_Thread__c = r.threadId);
            insert request;
            r.requestId = request.Id;
        } else {
            r.threadId = earlier.threadId;
            r.requestId = earlier.requestId;
        }

        String json = JSON.serialize(data);
        r.messageId = insertMessage(r.threadId, email, json, body).Id;

        consolidate(new List<Id>{ r.requestId });

        RFP_ProductEnquiryProcessor.ProcessorInput p =
            new RFP_ProductEnquiryProcessor.ProcessorInput();
        p.extractedJSON = json;
        p.rfpRequestId = r.requestId;
        p.sourceMessageId = r.messageId;
        RFP_ProductEnquiryProcessor.ProcessorOutput processed =
            RFP_ProductEnquiryProcessor.processProducts(
                new List<RFP_ProductEnquiryProcessor.ProcessorInput>{ p })[0];
        System.assertEquals(true, processed.success,
            'Products: ' + processed.errorMessage);

        RFP_CustomerMatchingService.MatchingInput m =
            new RFP_CustomerMatchingService.MatchingInput();
        m.rfpRequestId = r.requestId;
        m.sourceMessageId = r.messageId;
        RFP_CustomerMatchingService.MatchingOutput matched =
            RFP_CustomerMatchingService.matchCustomers(
                new List<RFP_CustomerMatchingService.MatchingInput>{ m })[0];
        System.assertEquals(true, matched.success,
            'Matching: ' + matched.message);

        return r;
    }

    private static RFP_Request__c getRequest(Id requestId) {
        return [
            SELECT Id, Lead__c, Contact__c, Account__c, Opportunity__c,
                   Requester_Name__c, Requester_First_Name__c,
                   Requester_Last_Name__c, Requester_Email__c,
                   Requester_Phone__c, Company_Name__c, Address__c,
                   Packaging__c, Payment_Details__c, Delivery_Terms__c,
                   Region__c, AI_Response__c
            FROM RFP_Request__c WHERE Id = :requestId
        ];
    }

    private static Lead getLead(Id leadId) {
        return [
            SELECT Id, Salutation, FirstName, LastName, Company, Email, Title,
                   Phone, MobilePhone, Fax, Website, Industry, AnnualRevenue,
                   NumberOfEmployees, Street, City, State, PostalCode, Country,
                   Description, LeadSource, Latest_Email_Body__c,
                   RFP_Request__c, IsConverted, ConvertedAccountId,
                   ConvertedContactId, ConvertedOpportunityId
            FROM Lead WHERE Id = :leadId
        ];
    }

    private static Integer logCount(Id recordId, String status) {
        return [
            SELECT COUNT() FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :('MAP-' + recordId)
            AND Status__c = :status
        ];
    }

    // Every problem the mapping wrote to the processing log.
    private static String mappingFailures() {
        List<String> messages = new List<String>();
        for (RFP_Processing_Event__c log : [
            SELECT Message__c FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c LIKE 'MAP-%' AND Status__c = 'Failed'
        ]) {
            messages.add(log.Message__c);
        }
        return String.join(messages, ' || ');
    }

    private static Lead convert(Id leadId, String opportunityName) {

        LeadStatus status = [
            SELECT MasterLabel FROM LeadStatus
            WHERE IsConverted = true LIMIT 1
        ];

        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(leadId);
        lc.setConvertedStatus(status.MasterLabel);

        if (opportunityName == null) {
            lc.setDoNotCreateOpportunity(true);
        } else {
            lc.setOpportunityName(opportunityName);
        }

        Database.DMLOptions options = new Database.DMLOptions();
        options.DuplicateRuleHeader.allowSave = true;

        Database.LeadConvertResult result = Database.convertLead(lc, options);
        System.assert(result.isSuccess(),
            'Lead conversion failed: ' + result.getErrors());

        return getLead(leadId);
    }

    // ---------- 1, 4, 8, 16: complete email, several products, new Lead,
    //            product lines read from the attachment ----------

    @IsTest
    static void completeEmailFillsRequestLeadAndProducts() {

        Test.startTest();
        Received r = receive(
            null, 'ananya@zq-zentrova.example.com',
            answer(fullCustomer(), fullCompany(), fullEnquiry(),
                new List<Object>{
                    product('Zqmapolium', 25), product('Zqmapidine', 100) }),
            'Please quote for the attached products.');
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);

        System.assertEquals('Ananya K Zqsharma', request.Requester_Name__c);
        System.assertEquals('Ananya', request.Requester_First_Name__c);
        System.assertEquals('Zqsharma', request.Requester_Last_Name__c);
        // The sender of the thread, never the address the AI read in the body.
        System.assertEquals('ananya@zq-zentrova.example.com',
            request.Requester_Email__c);
        System.assertEquals('+91 40 5550 1111', request.Requester_Phone__c);
        System.assertEquals('Zq Zentrova Lifesciences Pvt Ltd',
            request.Company_Name__c);
        System.assert(request.Address__c.contains('Baddi'));
        System.assertEquals('25 kg HDPE drums', request.Packaging__c);
        System.assertEquals('30 days from invoice', request.Payment_Details__c);
        System.assertEquals(
            RFP_FieldMappingService.picklistValue(
                RFP_Request__c.Delivery_Terms__c, 'FOB'),
            request.Delivery_Terms__c);
        System.assertEquals(
            RFP_FieldMappingService.picklistValue(
                RFP_Request__c.Region__c, 'India'),
            request.Region__c);
        System.assert(request.AI_Response__c.contains('02ABCDE1234F1Z5'),
            'The consolidated extraction keeps values without a field.');
        System.assertNotEquals(null, request.Lead__c, 'A Lead is created.');

        Lead lead = getLead(request.Lead__c);

        System.assertEquals('Ananya', lead.FirstName);
        System.assertEquals('Zqsharma', lead.LastName);
        System.assertEquals('Zq Zentrova Lifesciences Pvt Ltd', lead.Company);
        System.assertEquals('ananya@zq-zentrova.example.com', lead.Email);
        System.assertEquals('RFP', lead.LeadSource);
        System.assertEquals(
            expectedSalutation('Dr'),
            lead.Salutation);
        System.assertEquals('Procurement Executive', lead.Title);
        System.assertEquals('+91 40 5550 1111', lead.Phone);
        System.assertEquals('+91 98 5550 3333', lead.MobilePhone);
        System.assertEquals('+91 40 5550 5555', lead.Fax);
        System.assertEquals('www.zq-zentrova.example.com', lead.Website);
        System.assertEquals(firstIndustry(), lead.Industry);
        System.assert(lead.AnnualRevenue == 1250000,
            'Annual revenue: ' + lead.AnnualRevenue);
        System.assertEquals(350, lead.NumberOfEmployees);
        System.assertEquals('Plot 42, Phase II', lead.Street);
        System.assertEquals('Baddi', lead.City);
        System.assertEquals('Himachal Pradesh', lead.State);
        System.assertEquals('173205', lead.PostalCode);
        System.assertEquals('India', lead.Country);
        System.assertEquals(request.Id, lead.RFP_Request__c);
        System.assert(lead.Latest_Email_Body__c.contains(
            'Please quote for the attached products.'));

        String description = lead.Description;
        System.assert(description.startsWith(
            RFP_FieldMappingService.SUMMARY_MARKER));
        System.assert(description.contains('Zqmapolium 500 mg'));
        System.assert(description.contains('Zqmapidine 500 mg'));
        System.assert(description.contains('Quantity: 25 kg'));
        System.assert(description.contains('Payment terms: 30 days from invoice'));
        System.assert(description.contains('Quotation requested by: 2027-01-08'));
        System.assert(description.contains('INR 5,00,000'));
        System.assert(description.contains('GST number: 02ABCDE1234F1Z5'));
        System.assert(description.contains('Department: Procurement'));

        List<Product_Enquiry__c> lines = [
            SELECT Product_Name_Raw__c, Strength__c, Quantity__c, Unit_Raw__c,
                   Packaging__c, CAS_No__c, Pharmacopoeia__c, Source__c,
                   Specifications__c, Lead__c
            FROM Product_Enquiry__c
            WHERE RFP_Request__c = :r.requestId
            ORDER BY Quantity__c
        ];

        System.assertEquals(2, lines.size());
        System.assertEquals('Zqmapolium 500 mg', lines[0].Product_Name_Raw__c);
        // The strength is never taken for the quantity.
        System.assertEquals('500 mg', lines[0].Strength__c);
        System.assert(lines[0].Quantity__c == 25);
        System.assertEquals('kg', lines[0].Unit_Raw__c);
        System.assertEquals('25 kg drum', lines[0].Packaging__c);
        System.assertEquals('87120-72-7', lines[0].CAS_No__c);
        System.assertEquals(
            RFP_FieldMappingService.picklistValue(
                Product_Enquiry__c.Pharmacopoeia__c, 'USP'),
            lines[0].Pharmacopoeia__c);
        System.assertEquals(
            RFP_FieldMappingService.picklistValue(
                Product_Enquiry__c.Source__c, 'Attachment'),
            lines[0].Source__c);
        System.assert(lines[0].Specifications__c.contains('Strength: 500 mg'));
        System.assert(lines[0].Specifications__c.contains('Dosage form: Powder'));
        System.assert(lines[0].Specifications__c.contains('Export quality'));
        System.assertEquals(lead.Id, lines[1].Lead__c);

        System.assertEquals(0, logCount(r.requestId, 'Failed'));
    }

    // ---------- 2: customer details only in the signature ----------

    @IsTest
    static void signatureOnlyDetailsReachTheLead() {

        Received r = receive(
            null, 'zq.karthik.signature@gmail.com',
            answer(
                new Map<String, Object>{
                    'first_name' => null, 'last_name' => null,
                    'full_name' => 'Karthik Zqgoud',
                    'designation' => 'Procurement Manager', 'phone' => null },
                new Map<String, Object>{
                    'company_name' => 'Zq Zenith Pharma Pvt Ltd',
                    'country' => null, 'address' => 'Hyderabad' },
                null, null),
            'Regards, Karthik Zqgoud, Procurement Manager');

        RFP_Request__c request = getRequest(r.requestId);
        Lead lead = getLead(request.Lead__c);

        System.assertEquals('Karthik Zqgoud', request.Requester_Name__c);
        System.assertEquals('Karthik', lead.FirstName);
        System.assertEquals('Zqgoud', lead.LastName,
            'The name comes from the signature, not from the email address.');
        System.assertEquals('Procurement Manager', lead.Title);
        System.assertEquals('Zq Zenith Pharma Pvt Ltd', lead.Company);
        // A free-text address without parts goes to the street.
        System.assertEquals('Hyderabad', lead.Street);
        System.assertEquals(null, lead.Phone);
    }

    // ---------- 3: no customer information at all ----------

    @IsTest
    static void missingCustomerInformationStillCreatesTheLead() {

        Received r = receive(
            null, 'zqnoname@zq-noname.example.com',
            answer(
                new Map<String, Object>{
                    'first_name' => null, 'last_name' => null,
                    'email' => null, 'phone' => null },
                new Map<String, Object>{
                    'company_name' => null, 'country' => null,
                    'address' => null },
                null, null),
            'Please quote.');

        Lead lead = getLead(getRequest(r.requestId).Lead__c);

        System.assertEquals('zqnoname@zq-noname.example.com', lead.Email);
        System.assertNotEquals(null, lead.LastName);
        System.assertEquals(null, lead.Title);
        System.assertEquals(null, lead.Street);
        System.assertEquals(0, logCount(r.requestId, 'Failed'));
    }

    // ---------- 5: information spread over four emails ----------

    @IsTest
    static void detailsFromSeveralEmailsAreConsolidated() {

        String email = 'buyer@zq-multi.example.com';

        Received first = receive(
            null, email,
            answer(
                new Map<String, Object>{
                    'first_name' => 'Meera', 'last_name' => 'Zqnair' },
                null,
                new Map<String, Object>{
                    'description' => 'Need Zqmapolium urgently.' },
                new List<Object>{ product('Zqmapolium', 40) }),
            'Mail one body');

        Id leadId = getRequest(first.requestId).Lead__c;
        System.assertNotEquals(null, leadId);
        String derivedCompany = getLead(leadId).Company;

        receive(first, email,
            answer(null,
                new Map<String, Object>{
                    'company_name' => 'Zq Multi Pharma Pvt Ltd',
                    'company_phone' => '+91 22 5550 7000' },
                null, null),
            'Mail two body');

        Test.startTest();

        receive(first, email,
            answer(null,
                new Map<String, Object>{
                    'street' => '12 Zq Road', 'city' => 'Pune',
                    'state' => 'Maharashtra', 'postal_code' => '411001',
                    'country' => 'India' },
                new Map<String, Object>{ 'delivery_location' => 'Pune' },
                null),
            'Mail three body');

        receive(first, email,
            answer(null, null,
                new Map<String, Object>{
                    'packaging_requirements' => '50 kg fibre drums',
                    'payment_terms' => 'Advance payment' },
                null),
            'Mail four body');

        Test.stopTest();

        RFP_Request__c request = getRequest(first.requestId);

        System.assertEquals(leadId, request.Lead__c, 'No second Lead.');
        System.assertEquals('Meera', request.Requester_First_Name__c);
        System.assertEquals('Zq Multi Pharma Pvt Ltd', request.Company_Name__c);
        System.assert(request.Address__c.contains('12 Zq Road'));
        System.assertEquals('50 kg fibre drums', request.Packaging__c);
        System.assertEquals('Advance payment', request.Payment_Details__c);

        Lead lead = getLead(leadId);

        System.assertEquals('Meera', lead.FirstName);
        System.assertEquals('Zqnair', lead.LastName);
        System.assertNotEquals(derivedCompany, lead.Company);
        System.assertEquals('Zq Multi Pharma Pvt Ltd', lead.Company,
            'A Company derived from the email address is replaced.');
        System.assertEquals('+91 22 5550 7000', lead.Phone);
        System.assertEquals('12 Zq Road', lead.Street);
        System.assertEquals('Pune', lead.City);
        System.assert(lead.Description.contains('Need Zqmapolium urgently.'));
        System.assert(lead.Description.contains('Delivery location: Pune'));
        System.assert(lead.Description.contains('50 kg fibre drums'));
        System.assert(lead.Latest_Email_Body__c.contains('Mail one body'));
        System.assert(lead.Latest_Email_Body__c.contains('Mail four body'));
        System.assertEquals(1,
            [SELECT COUNT() FROM Lead WHERE Email = :email]);
        System.assertEquals(1, [
            SELECT COUNT() FROM Product_Enquiry__c
            WHERE RFP_Request__c = :first.requestId]);
    }

    // ---------- 6: existing Lead with missing information ----------

    @IsTest
    static void existingLeadGetsOnlyItsMissingFields() {

        String email = 'known@zq-known.example.com';

        Lead existing = new Lead(
            LastName = 'Zqknown', Company = 'Zq Known Co', Email = email,
            Phone = '111', Description = 'Typed by the sales user.',
            LeadSource = 'RFP');
        insert existing;

        Received r = receive(
            null, email,
            answer(
                new Map<String, Object>{
                    'first_name' => 'Other', 'last_name' => 'Name',
                    'phone' => '999', 'designation' => 'Buyer' },
                new Map<String, Object>{
                    'company_name' => 'Zq Another Name Ltd',
                    'website' => 'www.zq-known.example.com' },
                null, null),
            'Please quote.');

        System.assertEquals(existing.Id, getRequest(r.requestId).Lead__c);

        Lead lead = getLead(existing.Id);

        System.assertEquals('Zqknown', lead.LastName);
        System.assertEquals('Zq Known Co', lead.Company);
        System.assertEquals('111', lead.Phone);
        System.assertEquals('Typed by the sales user.', lead.Description,
            'A text typed by a user is never replaced.');
        System.assertEquals('Buyer', lead.Title);
        System.assertEquals('www.zq-known.example.com', lead.Website);
        System.assertEquals(r.requestId, lead.RFP_Request__c);
    }

    // ---------- 7: existing Account and Contact ----------

    @IsTest
    static void existingContactAndAccountKeepVerifiedValues() {

        String email = 'contact@zq-existing.example.com';

        Account account = new Account(
            Name = 'Zq Existing Customer Ltd',
            Website = 'https://verified.zq-existing.example.com');
        insert account;

        Contact contact = new Contact(
            FirstName = 'Zq', LastName = 'Existing', Email = email,
            AccountId = account.Id, Phone = '222');
        insert contact;

        Test.startTest();
        Received r = receive(
            null, email,
            answer(
                new Map<String, Object>{
                    'first_name' => 'Zq', 'last_name' => 'Existing',
                    'phone' => '333', 'mobile_phone' => '444',
                    'designation' => 'Head of Purchase',
                    'department' => 'Purchase' },
                new Map<String, Object>{
                    'company_name' => 'Zq Existing Customer Ltd',
                    'website' => 'www.other.example.com',
                    'street' => '5 Zq Street', 'city' => 'Chennai',
                    'country' => 'India' },
                new Map<String, Object>{
                    'request_summary' => 'Repeat requirement.' },
                null),
            'Please quote.');
        Test.stopTest();

        System.assertEquals('', mappingFailures());

        RFP_Request__c request = getRequest(r.requestId);

        System.assertEquals(null, request.Lead__c, 'No Lead for a Contact.');
        System.assertEquals(contact.Id, request.Contact__c);
        System.assertEquals(account.Id, request.Account__c);
        System.assertNotEquals(null, request.Opportunity__c);

        contact = [
            SELECT Phone, MobilePhone, Title, Department, MailingCity
            FROM Contact WHERE Id = :contact.Id
        ];
        System.assertEquals('222', contact.Phone);
        System.assertEquals('444', contact.MobilePhone);
        System.assertEquals('Head of Purchase', contact.Title);
        System.assertEquals('Purchase', contact.Department);
        System.assertEquals('Chennai', contact.MailingCity);

        account = [
            SELECT Website, BillingCity, ShippingCity
            FROM Account WHERE Id = :account.Id
        ];
        System.assertEquals('https://verified.zq-existing.example.com',
            account.Website);
        System.assertEquals('Chennai', account.BillingCity);
        System.assertEquals(null, account.ShippingCity,
            'Shipping is never assumed to be the billing address.');

        Opportunity opp = [
            SELECT Description, RFP_Request__c, AccountId
            FROM Opportunity WHERE Id = :request.Opportunity__c
        ];
        System.assertEquals(account.Id, opp.AccountId);
        System.assertEquals(request.Id, opp.RFP_Request__c);
        System.assert(opp.Description.startsWith(
            RFP_FieldMappingService.SUMMARY_MARKER));
        System.assert(opp.Description.contains('Repeat requirement.'));
    }

    // ---------- 9: conversion with Opportunity ----------

    @IsTest
    static void conversionWithOpportunity() {

        String email = 'ananya@zq-convert.example.com';
        Map<String, Object> company = fullCompany();
        company.put('company_name', 'Zq Convert Lifesciences Pvt Ltd');

        Received r = receive(
            null, email,
            answer(fullCustomer(), company, fullEnquiry(), null),
            'Please quote.');

        Id leadId = getRequest(r.requestId).Lead__c;

        Test.startTest();
        Lead converted =
            convert(leadId, 'Zq Convert Lifesciences Pvt Ltd-');
        Test.stopTest();

        Account account = [
            SELECT Name, Phone, Website, BillingStreet, BillingCity,
                   ShippingStreet, ShippingCity, Description
            FROM Account WHERE Id = :converted.ConvertedAccountId
        ];
        System.assertEquals('Zq Convert Lifesciences Pvt Ltd', account.Name);
        System.assertEquals('+91 40 5550 2222', account.Phone,
            'The Account gets the company phone, not the person\'s phone.');
        System.assertEquals('www.zq-zentrova.example.com', account.Website);
        System.assertEquals('Baddi', account.BillingCity);
        System.assertEquals('Warehouse 7', account.ShippingStreet);
        System.assertEquals('Zq Ship City', account.ShippingCity);
        System.assert(account.Description.startsWith(
            RFP_FieldMappingService.COMPANY_MARKER));
        System.assert(account.Description.contains('02ABCDE1234F1Z5'));

        Contact contact = [
            SELECT FirstName, LastName, Email, Phone, MobilePhone, OtherPhone,
                   Title, Department, MailingCity, AccountId
            FROM Contact WHERE Id = :converted.ConvertedContactId
        ];
        System.assertEquals('Zqsharma', contact.LastName);
        System.assertEquals(email, contact.Email);
        System.assertEquals('+91 40 5550 1111', contact.Phone);
        System.assertEquals('+91 98 5550 3333', contact.MobilePhone);
        System.assertEquals('+91 40 5550 4444', contact.OtherPhone);
        System.assertEquals('Procurement Executive', contact.Title);
        System.assertEquals('Procurement', contact.Department);
        System.assertEquals('Baddi', contact.MailingCity);
        System.assertEquals(account.Id, contact.AccountId);

        System.assertEquals('', mappingFailures());

        Opportunity opp = [
            SELECT Name, Description, NextStep, RFP_Request__c, AccountId,
                   LeadSource
            FROM Opportunity WHERE Id = :converted.ConvertedOpportunityId
        ];
        System.assertEquals(
            'Zq Convert Lifesciences Pvt Ltd - Zq API requirement', opp.Name);
        System.assertEquals(r.requestId, opp.RFP_Request__c);
        System.assertEquals(account.Id, opp.AccountId);
        System.assertEquals('RFP', opp.LeadSource);
        System.assert(opp.Description.startsWith(
            RFP_FieldMappingService.SUMMARY_MARKER));
        System.assert(opp.Description.contains('25 kg HDPE drums'));
        System.assert(opp.NextStep.contains('2027-01-08'));
        System.assertEquals(0, logCount(r.requestId, 'Failed'));
    }

    // ---------- 11: follow-up email after the Lead conversion ----------

    @IsTest
    static void followUpEmailAfterConversion() {

        String email = 'ananya@zq-followup.example.com';
        Map<String, Object> customer = fullCustomer();
        customer.remove('alternate_phone');
        Map<String, Object> company = fullCompany();
        company.put('company_name', 'Zq Followup Lifesciences Pvt Ltd');

        // The state after the first email, with a converted Lead.
        Received r = new Received();
        r.threadId = insertThread(email).Id;
        RFP_Request__c newRequest =
            new RFP_Request__c(Email_Thread__c = r.threadId);
        insert newRequest;
        r.requestId = newRequest.Id;
        insertMessage(r.threadId, email,
            JSON.serialize(answer(customer, company, fullEnquiry(), null)),
            'Please quote.');
        consolidate(new List<Id>{ r.requestId });

        Lead lead = new Lead(
            FirstName = 'Ananya', LastName = 'Zqsharma', Email = email,
            Company = 'Zq Followup Lifesciences Pvt Ltd',
            Phone = '+91 40 5550 1111', MobilePhone = '+91 98 5550 3333',
            LeadSource = 'RFP');
        insert lead;
        Id leadId = lead.Id;

        newRequest.Lead__c = leadId;
        update newRequest;

        Lead converted =
            convert(leadId, 'Zq Followup Lifesciences Pvt Ltd-');

        Opportunity opp = [
            SELECT Name, Description FROM Opportunity
            WHERE Id = :converted.ConvertedOpportunityId
        ];
        System.assert(opp.Description.startsWith(
            RFP_FieldMappingService.SUMMARY_MARKER));

        Account account = new Account(Id = converted.ConvertedAccountId);

        Contact contact = [
            SELECT OtherPhone FROM Contact
            WHERE Id = :converted.ConvertedContactId
        ];
        System.assertEquals(null, contact.OtherPhone);

        // Follow-up email after the conversion.
        Test.startTest();
        receive(r, email,
            answer(
                new Map<String, Object>{
                    'mobile_phone' => '+91 90 0000 0000',
                    'alternate_phone' => '+91 40 5550 4444' },
                null,
                new Map<String, Object>{
                    'special_instructions' => 'Deliver on weekdays only.' },
                null),
            'One more thing.');
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);
        System.assertEquals(converted.ConvertedContactId, request.Contact__c);
        System.assertEquals(converted.ConvertedOpportunityId,
            request.Opportunity__c);

        contact = [
            SELECT MobilePhone, OtherPhone FROM Contact
            WHERE Id = :converted.ConvertedContactId
        ];
        System.assertEquals('+91 98 5550 3333', contact.MobilePhone,
            'An existing value is kept.');
        System.assertEquals('+91 40 5550 4444', contact.OtherPhone,
            'A missing value is filled on the converted Contact.');

        account = [SELECT Name FROM Account WHERE Id = :account.Id];
        System.assertEquals('Zq Followup Lifesciences Pvt Ltd', account.Name);

        opp = [SELECT Description FROM Opportunity WHERE Id = :opp.Id];
        System.assert(opp.Description.contains('Deliver on weekdays only.'),
            'The generated summary is refreshed.');

        System.assert(getLead(leadId).IsConverted);
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Email = :email],
            'No new Lead after the conversion.');
        System.assertEquals(0, logCount(r.requestId, 'Failed'));
    }

    // ---------- 10: conversion without Opportunity ----------

    @IsTest
    static void conversionWithoutOpportunity() {

        Map<String, Object> company = fullCompany();
        company.put('company_name', 'Zq NoOpp Lifesciences Pvt Ltd');

        Received r = receive(
            null, 'ananya@zq-noopp.example.com',
            answer(fullCustomer(), company, fullEnquiry(), null),
            'Please quote.');

        Test.startTest();
        Lead converted = convert(getRequest(r.requestId).Lead__c, null);
        Test.stopTest();

        System.assertEquals(null, converted.ConvertedOpportunityId);

        Account account = [
            SELECT Phone, ShippingCity FROM Account
            WHERE Id = :converted.ConvertedAccountId
        ];
        System.assertEquals('+91 40 5550 2222', account.Phone);
        System.assertEquals('Zq Ship City', account.ShippingCity);

        Contact contact = [
            SELECT Department FROM Contact
            WHERE Id = :converted.ConvertedContactId
        ];
        System.assertEquals('Procurement', contact.Department);
        System.assertEquals(0, logCount(r.requestId, 'Failed'));
    }

    // ---------- 12 and 13: blanks never overwrite, repeated email ----------

    @IsTest
    static void blankValuesAndRepeatedEmailsChangeNothing() {

        String email = 'buyer@zq-blank.example.com';
        Map<String, Object> first = answer(
            new Map<String, Object>{
                'first_name' => 'Ravi', 'last_name' => 'Zqkumar',
                'phone' => '+91 80 5550 1000', 'designation' => 'Director' },
            new Map<String, Object>{
                'company_name' => 'Zq Blank Pharma Ltd',
                'address' => 'Bengaluru' },
            new Map<String, Object>{ 'payment_terms' => 'LC at sight' },
            null);

        Received r = receive(null, email, first, 'Mail one');
        Id leadId = getRequest(r.requestId).Lead__c;

        Test.startTest();

        // Null, empty and dummy values.
        receive(r, email,
            answer(
                new Map<String, Object>{
                    'first_name' => null, 'last_name' => '',
                    'phone' => 'N/A', 'designation' => '  ' },
                new Map<String, Object>{
                    'company_name' => 'null', 'address' => null },
                new Map<String, Object>{ 'payment_terms' => 'Not specified' },
                null),
            'Mail two');

        // The same email content again.
        receive(r, email, first, 'Mail one');

        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);
        System.assertEquals('Ravi', request.Requester_First_Name__c);
        System.assertEquals('Zqkumar', request.Requester_Last_Name__c);
        System.assertEquals('+91 80 5550 1000', request.Requester_Phone__c);
        System.assertEquals('Zq Blank Pharma Ltd', request.Company_Name__c);
        System.assertEquals('Bengaluru', request.Address__c);
        System.assertEquals('LC at sight', request.Payment_Details__c);
        System.assert(request.AI_Response__c.contains('Director'));
        System.assert(!request.AI_Response__c.contains(' -> '),
            'A repeated value is not a conflict.');

        Lead lead = getLead(leadId);
        System.assertEquals('Zqkumar', lead.LastName);
        System.assertEquals('+91 80 5550 1000', lead.Phone);
        System.assertEquals('Director', lead.Title);
        System.assertEquals('Zq Blank Pharma Ltd', lead.Company);

        System.assertEquals(leadId, request.Lead__c);
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Email = :email],
            'A repeated email never creates a second Lead.');
        System.assertEquals(0, logCount(r.requestId, 'Skipped'));
    }

    // ---------- 14: invalid AI answer ----------

    @IsTest
    static void invalidAnswerIsIgnored() {

        RFP_Email_Thread__c thread =
            insertThread('buyer@zq-invalid.example.com');
        RFP_Request__c request =
            new RFP_Request__c(Email_Thread__c = thread.Id);
        insert request;

        insertMessage(thread.Id, 'buyer@zq-invalid.example.com',
            '{broken', 'x');
        insertMessage(thread.Id, 'buyer@zq-invalid.example.com',
            '["not", "an", "object"]', 'x');

        consolidate(new List<Id>{ request.Id });

        request = getRequest(request.Id);
        System.assertEquals(null, request.AI_Response__c);
        System.assertEquals(null, request.Requester_Name__c);
        System.assertEquals('buyer@zq-invalid.example.com',
            request.Requester_Email__c);

        System.assertEquals(null, RFP_FieldMappingService.parse('{broken'));
        System.assertEquals(null, RFP_FieldMappingService.parse('[]'));
        System.assertEquals(null, RFP_FieldMappingService.parse(null));
        // Code fences around the JSON are tolerated.
        System.assertEquals('b', (String) RFP_FieldMappingService.parse(
            '```json\n{"a":"b"}\n```').get('a'));

        // Records without consolidated data are left alone.
        RFP_FieldMappingService.syncRelatedRecords(
            new Set<Id>{ request.Id }, null);
        RFP_FieldMappingService.syncRelatedRecords(null, null);
        RFP_FieldMappingService.prepareNewLeads(
            new List<Lead>{ new Lead(LastName = 'Zq') },
            new List<Id>{ request.Id });
        System.assertEquals(0, logCount(request.Id, 'Failed'));
    }

    // ---------- 15: conflicting customer information ----------

    @IsTest
    static void conflictingDetailsAreFlaggedForReview() {

        String email = 'buyer@zq-conflict.example.com';

        Received r = receive(
            null, email,
            answer(
                new Map<String, Object>{
                    'first_name' => 'Divya', 'last_name' => 'Zqrao',
                    'phone' => '+91 44 5550 1000' },
                new Map<String, Object>{
                    'company_name' => 'Zq Conflict Pharma Ltd' },
                null, null),
            'Mail one');

        Id leadId = getRequest(r.requestId).Lead__c;

        Test.startTest();
        receive(r, email,
            answer(
                new Map<String, Object>{ 'phone' => '+91 44 5550 2000' },
                new Map<String, Object>{
                    'company_name' => 'ZQ CONFLICT PHARMA LTD.' },
                null, null),
            'Mail two');
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);

        // The RFP Request shows the latest customer value.
        System.assertEquals('+91 44 5550 2000', request.Requester_Phone__c);
        System.assert(request.AI_Response__c.contains('conflicts'));
        System.assert(request.AI_Response__c.contains('+91 44 5550 1000'));
        System.assert(!request.AI_Response__c.contains('company_name:'),
            'The same name in another spelling is not a conflict.');

        // The Lead keeps the value it already had and shows the conflict.
        Lead lead = getLead(leadId);
        System.assertEquals('+91 44 5550 1000', lead.Phone);
        System.assert(lead.Description.contains('Conflicting details to review'));

        System.assertEquals(1, logCount(r.requestId, 'Skipped'),
            'The conflict is reported once.');

        RFP_Processing_Event__c log = [
            SELECT Message__c FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :('MAP-' + r.requestId)
            AND Status__c = 'Skipped' LIMIT 1
        ];
        System.assert(log.Message__c.startsWith('REVIEW'));
        System.assert(log.Message__c.contains('customer_details.phone'));
    }

    // ---------- 17: bulk ----------

    @IsTest
    static void bulkRequestsAreMappedInOneRun() {

        Integer size = 10;
        List<RFP_Email_Thread__c> threads = new List<RFP_Email_Thread__c>();

        for (Integer i = 0; i < size; i++) {
            counter++;
            threads.add(new RFP_Email_Thread__c(
                Thread_Key__c = 'ZQMAP:BULK:' + i,
                Normalized_Subject__c = 'zq bulk ' + i,
                Requester_Email__c = 'bulk' + i + '@zq-bulk' + i + '.example.com',
                First_Message_At__c = System.now(),
                Last_Message_At__c = System.now()));
        }
        insert threads;

        List<RFP_Request__c> requests = new List<RFP_Request__c>();
        List<RFP_Email_Message__c> messages = new List<RFP_Email_Message__c>();

        for (Integer i = 0; i < size; i++) {
            requests.add(new RFP_Request__c(Email_Thread__c = threads[i].Id));
            messages.add(new RFP_Email_Message__c(
                Email_Thread__c = threads[i].Id,
                Message_Id__c = '<zq-map-bulk-' + i + '@example.com>',
                Direction__c = 'Inbound',
                From_Address__c = threads[i].Requester_Email__c,
                Subject__c = 'RFQ', Body_Text__c = 'Bulk body ' + i,
                Processing_Status__c = 'Processed',
                Extracted_JSON__c = JSON.serialize(answer(
                    new Map<String, Object>{
                        'first_name' => 'Bulk', 'last_name' => 'Zqbuyer' + i,
                        'designation' => 'Buyer ' + i },
                    new Map<String, Object>{
                        'company_name' => 'Zq Bulk Pharma ' + i + ' Ltd',
                        'city' => 'City ' + i },
                    null, null))));
        }
        insert requests;
        insert messages;

        List<Id> requestIds = new List<Id>();
        List<RFP_CustomerMatchingService.MatchingInput> inputs =
            new List<RFP_CustomerMatchingService.MatchingInput>();

        for (RFP_Request__c request : requests) {
            requestIds.add(request.Id);
            RFP_CustomerMatchingService.MatchingInput m =
                new RFP_CustomerMatchingService.MatchingInput();
            m.rfpRequestId = request.Id;
            inputs.add(m);
        }

        Test.startTest();
        consolidate(requestIds);
        RFP_CustomerMatchingService.matchCustomers(inputs);
        Test.stopTest();

        List<RFP_Request__c> saved = [
            SELECT Lead__r.Title, Lead__r.City, Lead__r.Company,
                   Lead__r.RFP_Request__c, Company_Name__c
            FROM RFP_Request__c WHERE Id IN :requestIds
        ];
        System.assertEquals(size, saved.size());

        for (RFP_Request__c request : saved) {
            System.assertNotEquals(null, request.Lead__c);
            System.assert(request.Lead__r.Title.startsWith('Buyer '));
            System.assert(request.Lead__r.City.startsWith('City '));
            System.assertEquals(request.Company_Name__c, request.Lead__r.Company);
            System.assertEquals(request.Id, request.Lead__r.RFP_Request__c);
        }
    }

    // ---------- 18: restricted field permissions ----------

    @IsTest
    static void fieldsWithoutPermissionAreSkippedAndReported() {

        RFP_FieldMappingService.testDeniedFields =
            new Set<String>{ 'Lead.Title', 'Lead.Website' };

        Received r = receive(
            null, 'ananya@zq-restricted.example.com',
            answer(fullCustomer(), fullCompany(), fullEnquiry(), null),
            'Please quote.');

        RFP_Request__c request = getRequest(r.requestId);
        Lead lead = getLead(request.Lead__c);

        System.assertEquals(null, lead.Title);
        System.assertEquals(null, lead.Website);
        System.assertEquals('+91 98 5550 3333', lead.MobilePhone,
            'Permitted fields are still filled.');
        System.assert(RFP_FieldMappingService.skippedFields.contains(
            'Lead.Title: no permission to write the field'));
        System.assert(request.AI_Response__c.contains('Procurement Executive'),
            'The value stays available on the RFP Request.');

        RFP_Processing_Event__c log = [
            SELECT Message__c FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :('MAP-' + r.requestId)
            AND Status__c = 'Skipped' LIMIT 1
        ];
        System.assert(log.Message__c.contains('Lead.Website'));
    }

    @IsTest
    static void systemContextWritesTheMappedFields() {

        // The email job runs as the Automated Process user.
        RFP_FieldMappingService.testSystemContext = true;

        Received r = receive(
            null, 'ananya@zq-system.example.com',
            answer(fullCustomer(), fullCompany(), fullEnquiry(), null),
            'Please quote.');

        Lead lead = getLead(getRequest(r.requestId).Lead__c);
        System.assertEquals('Procurement Executive', lead.Title);
        System.assertEquals('Baddi', lead.City);
    }

    // ---------- value checks ----------

    @IsTest
    static void valuesAreValidatedBeforeTheyAreWritten() {

        System.assert(RFP_FieldMappingService.toDecimal('1,250') == 1250);
        System.assert(
            RFP_FieldMappingService.toDecimal('INR 5,00,000') == 500000);
        System.assertEquals(null, RFP_FieldMappingService.toDecimal('5 lakh'));
        System.assertEquals(null,
            RFP_FieldMappingService.toDecimal('USD 2 million'));
        System.assertEquals(null, RFP_FieldMappingService.toDecimal('200-500'));
        System.assertEquals(null, RFP_FieldMappingService.toDecimal('many'));

        System.assertEquals('500 mg',
            RFP_FieldMappingService.strengthWithUnit('500', 'mg'));
        System.assertEquals('500 mg',
            RFP_FieldMappingService.strengthWithUnit('500 mg', 'mg'));
        System.assertEquals(null,
            RFP_FieldMappingService.strengthWithUnit(null, 'mg'));

        System.assertEquals(null, RFP_FieldMappingService.picklistValue(
            Product_Enquiry__c.Pharmacopoeia__c, 'Zq house standard'));
        System.assertEquals(null, RFP_FieldMappingService.clean('Unknown'));
        System.assertEquals('x', RFP_FieldMappingService.clean(' x '));

        System.assertEquals('Strength: 5 mg',
            RFP_FieldMappingService.productSpecifications(
                'Strength: 5 mg', new Map<String, Object>()));
        System.assertEquals(null,
            RFP_FieldMappingService.productSpecifications(null, null));
        System.assertEquals(
            'Pharmacopoeia: Zq house standard; Required delivery: 2027-02-01',
            RFP_FieldMappingService.productSpecifications(
                null,
                new Map<String, Object>{
                    'pharmacopoeia' => 'Zq house standard',
                    'required_delivery_date' => '2027-02-01' }));

        // Invalid values are skipped, not written: industry and employees.
        Received r = receive(
            null, 'buyer@zq-values.example.com',
            answer(
                new Map<String, Object>{
                    'first_name' => 'Val', 'last_name' => 'Zqcheck',
                    'salutation' => 'Captain' },
                new Map<String, Object>{
                    'company_name' => 'Zq Values Ltd',
                    'industry' => 'Zq not an industry',
                    'number_of_employees' => '200-500',
                    'annual_revenue' => 'USD 2 million' },
                null, null),
            'Please quote.');

        Lead lead = getLead(getRequest(r.requestId).Lead__c);
        System.assertEquals(null, lead.Industry);
        System.assertEquals(null, lead.NumberOfEmployees);
        System.assertEquals(null, lead.AnnualRevenue);
        System.assertEquals(null, lead.Salutation);
        System.assert(lead.Description.contains('Zq not an industry'),
            'A value that fits no field stays visible in the summary.');
    }
}