/**
 * Regression tests for the RFP automation. The AI call itself cannot run in
 * tests, so receive() starts from its JSON answer and runs the same steps, in
 * the same order, as RFP_Email_Extraction_Flow.
 */
@IsTest
private class RFP_AutomationTest {

    private static final String PRODUCT = 'Zqtestolium 10 mg';
    private static Integer counter = 0;

    private class Received {
        Id threadId;
        Id requestId;
        Id messageId;
    }

    private class RecordingExtractor
        implements RFP_EmailProcessingQueueable.Extractor {
        List<Id> extracted = new List<Id>();
        public void extract(Id messageId) {
            extracted.add(messageId);
        }
    }

    // ---------- helpers ----------

    private static Map<String, Object> line(String name, String strength, Decimal qty) {
        return new Map<String, Object>{
            'product_name' => name, 'strength' => strength,
            'dosage_form' => null, 'quantity' => qty,
            'unit_of_measurement' => 'kg', 'packaging' => null
        };
    }

    private static String answer(
        String type, String firstName, String lastName, List<Object> lines
    ) {
        return JSON.serialize(new Map<String, Object>{
            'customer_details' => new Map<String, Object>{
                'first_name' => firstName, 'last_name' => lastName,
                'email' => null, 'phone' => null
            },
            'company_details' => new Map<String, Object>{
                'company_name' => 'Zq Test Pharma', 'country' => null, 'address' => null
            },
            'enquiry_details' => new Map<String, Object>{
                'enquiry_type' => type, 'subject' => 'Test', 'description' => null
            },
            'products' => lines
        });
    }

    private static Product2 insertProduct() {
        Product2 p = new Product2(Name = PRODUCT, IsActive = true);
        insert p;
        return p;
    }

    private static RFP_Email_Thread__c insertThread(String email) {
        counter++;
        RFP_Email_Thread__c t = new RFP_Email_Thread__c(
            Thread_Key__c = 'TEST:' + counter,
            Normalized_Subject__c = 'test ' + counter,
            Requester_Email__c = email,
            First_Message_At__c = System.now(),
            Last_Message_At__c = System.now()
        );
        insert t;
        return t;
    }

    private static RFP_Email_Message__c newMessage(Id threadId, String status) {
        counter++;
        return new RFP_Email_Message__c(
            Email_Thread__c = threadId,
            Message_Id__c = '<automation-test-' + counter + '@example.com>',
            Direction__c = 'Inbound',
            From_Address__c = 'buyer@zq-customer.example.com',
            Subject__c = 'RFQ',
            Body_Text__c = 'Please quote.',
            Processing_Status__c = status
        );
    }

    private static Received receive(Received earlier, String email, String json) {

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

        RFP_Email_Message__c message = newMessage(r.threadId, 'Processed');
        message.From_Address__c = email;
        message.Extracted_JSON__c = json;
        insert message;
        r.messageId = message.Id;

        RFP_CustomerDataConsolidationService.ConsolidationInput c =
            new RFP_CustomerDataConsolidationService.ConsolidationInput();
        c.rfpRequestId = r.requestId;
        RFP_CustomerDataConsolidationService.consolidate(
            new List<RFP_CustomerDataConsolidationService.ConsolidationInput>{ c });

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
            SELECT Id, OwnerId, Lead__c, Contact__c, Account__c,
                   Opportunity__c, Ack_Sent_At__c
            FROM RFP_Request__c WHERE Id = :requestId
        ];
    }

    private static List<Product_Enquiry__c> enquiries(Id requestId) {
        return [
            SELECT Id, Product__c, Match_Status__c, Lead__c, Opportunity__c,
                   Opportunity_Line_Item_Id__c, Quantity__c
            FROM Product_Enquiry__c
            WHERE RFP_Request__c = :requestId
            ORDER BY CreatedDate, Id
        ];
    }

    private static Integer logCount(String correlationId, String status) {
        return [
            SELECT COUNT() FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :correlationId AND Status__c = :status
        ];
    }

    private static Contact insertCustomer(String email) {
        Account a = new Account(Name = 'Zq Existing Customer Ltd');
        insert a;
        Contact c = new Contact(LastName = 'Existing', Email = email, AccountId = a.Id);
        insert c;
        return c;
    }

    private static Database.LeadConvertResult convert(Id leadId) {
        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(leadId);
        lc.setConvertedStatus(
            [SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);
        lc.setDoNotCreateOpportunity(false);
        return Database.convertLead(lc, false);
    }

    private static Messaging.InboundEmail inbound(String messageId) {
        Messaging.InboundEmail email = new Messaging.InboundEmail();
        email.fromAddress = 'buyer@zq-customer.example.com';
        email.toAddresses = new List<String>{ 'rfp@example.com' };
        email.subject = 'RFQ ' + messageId;
        email.plainTextBody = 'Please quote.';
        email.messageId = messageId;
        email.references = new List<String>();
        return email;
    }

    private static RFP_Email_Message__c capture(Messaging.InboundEmail email) {
        Messaging.InboundEmailResult result = new RFP_EmailServiceHandler()
            .handleInboundEmail(email, new Messaging.InboundEnvelope());
        System.assertEquals(true, result.success);
        return [
            SELECT Id, Processing_Status__c, Last_Error__c, Ignore_Reason__c,
                   Attachments_Read__c, Attachment_Count__c
            FROM RFP_Email_Message__c WHERE Message_Id__c = :email.messageId
        ];
    }

    // ---------- new and existing customers ----------

    @IsTest
    static void newCustomerGetsLeadNotificationAndOneAcknowledgement() {
        Product2 product = insertProduct();

        Test.startTest();
        Received r = receive(null, 'new.buyer@zq-new.example.com',
            answer('RFP', 'Asha', 'Rao', new List<Object>{ line('Zqtestolium', '10 mg', 5) }));
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);
        Lead lead = [
            SELECT LastName, Email, LeadSource, OwnerId FROM Lead WHERE Id = :request.Lead__c
        ];
        System.assertEquals('Rao', lead.LastName);
        System.assertEquals('new.buyer@zq-new.example.com', lead.Email);
        System.assertEquals('RFP', lead.LeadSource);
        System.assertEquals(request.OwnerId, lead.OwnerId,
            'The Lead owner must follow the RFP Request owner.');

        List<Product_Enquiry__c> pes = enquiries(r.requestId);
        System.assertEquals(1, pes.size());
        System.assertEquals('Matched', pes[0].Match_Status__c);
        System.assertEquals(product.Id, pes[0].Product__c);
        System.assertEquals(request.Lead__c, pes[0].Lead__c);

        System.assertEquals(1, RFP_CustomerMatchingService.consolidatedTitles.size());
        System.assertEquals(1, RFP_CustomerMatchingService.leadAckSubjects.size());
        System.assertNotEquals(null, request.Ack_Sent_At__c);
        System.assertEquals(1, logCount('LEADACK-' + r.requestId, 'Success'));
    }

    @IsTest
    static void mixedProductsStillCreateLeadAndOneTaskForTheUnmatched() {
        insertProduct();

        Test.startTest();
        Received r = receive(null, 'mixed@zq-mixed.example.com',
            answer('RFP', 'Mira', 'Shah', new List<Object>{
                line('Zqtestolium', '10 mg', 5), line('Zqunknownium', '20 mg', 7) }));
        Test.stopTest();

        System.assertNotEquals(null, getRequest(r.requestId).Lead__c,
            'An unmatched product must not block the Lead.');

        Id unmatchedId;
        Integer matched = 0;
        for (Product_Enquiry__c pe : enquiries(r.requestId)) {
            if (pe.Match_Status__c == 'Matched') {
                matched++;
            } else {
                unmatchedId = pe.Id;
            }
        }
        System.assertEquals(1, matched);
        System.assertNotEquals(null, unmatchedId);
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :unmatchedId],
            'One review Task per unmatched product.');
    }

    @IsTest
    static void missingCustomerNameStillCreatesLead() {
        Test.startTest();
        Received r = receive(null, 'purchase@zq-noname.example.com',
            answer('RFP', null, null, new List<Object>{ line('Zqunknownium', null, 1) }));
        Test.stopTest();

        Id leadId = getRequest(r.requestId).Lead__c;
        System.assertNotEquals(null, leadId);
        System.assertEquals('purchase',
            [SELECT LastName FROM Lead WHERE Id = :leadId].LastName);
    }

    @IsTest
    static void existingLeadIsReusedWithoutAcknowledgement() {
        Lead existing = new Lead(LastName = 'Known', Company = 'Zq Known Co',
            Email = 'known@zq-known.example.com', LeadSource = 'Web');
        insert existing;

        Test.startTest();
        Received r = receive(null, 'Known@ZQ-known.example.com',
            answer('RFP', 'K', 'Known', new List<Object>{ line('Zqunknownium', null, 1) }));
        Test.stopTest();

        System.assertEquals(existing.Id, getRequest(r.requestId).Lead__c);
        System.assertEquals(1,
            [SELECT COUNT() FROM Lead WHERE Email = 'known@zq-known.example.com']);
        System.assertEquals(0, RFP_CustomerMatchingService.leadAckSubjects.size());
    }

    @IsTest
    static void existingContactGetsOpportunityWithProductAndNoLead() {
        insertProduct();
        Contact c = insertCustomer('contact@zq-existing.example.com');

        Test.startTest();
        Received r = receive(null, 'contact@zq-existing.example.com',
            answer('RFP', 'E', 'Existing', new List<Object>{ line('Zqtestolium', '10 mg', 3) }));
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);
        System.assertEquals(null, request.Lead__c);
        System.assertEquals(c.Id, request.Contact__c);
        System.assertEquals(c.AccountId, request.Account__c);
        System.assertNotEquals(null, request.Opportunity__c);
        System.assertEquals(1, [
            SELECT COUNT() FROM OpportunityLineItem
            WHERE OpportunityId = :request.Opportunity__c
        ]);
    }

    @IsTest
    static void existingOpenOpportunityIsReused() {
        Contact c = insertCustomer('opp@zq-existing.example.com');
        Opportunity open = new Opportunity(Name = 'Zq open', AccountId = c.AccountId,
            StageName = 'Prospecting', CloseDate = Date.today().addDays(10));
        insert open;

        Test.startTest();
        Received r = receive(null, 'opp@zq-existing.example.com',
            answer('RFP', 'E', 'Existing', new List<Object>{ line('Zqunknownium', null, 3) }));
        Test.stopTest();

        System.assertEquals(open.Id, getRequest(r.requestId).Opportunity__c);
        System.assertEquals(1,
            [SELECT COUNT() FROM Opportunity WHERE AccountId = :c.AccountId]);
    }

    @IsTest
    static void repeatOrderLeadIsAcknowledgedOnce() {
        insertProduct();
        String email = 'repeat@zq-existing.example.com';
        insertCustomer(email);
        String json = answer('RFP', 'E', 'Existing',
            new List<Object>{ line('Zqtestolium', '10 mg', 3) });
        Received first = receive(null, email, json);
        System.assertEquals(0, [SELECT COUNT() FROM Lead WHERE Email = :email]);

        Test.startTest();
        receive(first, email, json);
        Test.stopTest();

        Lead repeatLead = [SELECT Id FROM Lead WHERE Email = :email];
        RFP_Request__c repeatRequest = [
            SELECT Id FROM RFP_Request__c WHERE Lead__c = :repeatLead.Id
        ];
        System.assertEquals(1, RFP_RepeatOrderLeadService.sentBodies.size());
        System.assertEquals(1, logCount('LEADACK-' + repeatRequest.Id, 'Success'));
        System.assertEquals(1, RFP_CustomerMatchingService.leadAckSubjects.size());
    }

    @IsTest
    static void answerToAcknowledgementReturnsToTheSameThread() {
        Received r = receive(null, 'buyer@zq-customer.example.com',
            answer('RFP', 'Thr', 'Ead', new List<Object>{ line('Zqunknownium', null, 1) }));
        String customerMessageId = [
            SELECT Message_Id__c FROM RFP_Email_Message__c WHERE Id = :r.messageId
        ].Message_Id__c;
        System.assertEquals(new List<String>{ customerMessageId },
            RFP_CustomerMatchingService.leadAckReplyTo);

        // The customer answers our acknowledgement: mail clients keep its
        // References and add the (to us unknown) Message-ID of our email.
        Messaging.InboundEmail reply = inbound('<answer@zq.example.com>');
        reply.subject = 'Re: Acknowledgement of Your Request';
        reply.inReplyTo = '<our-acknowledgement@salesforce.example.com>';
        reply.references = new List<String>{ customerMessageId, reply.inReplyTo };

        Test.startTest();
        RFP_Email_Message__c message = capture(reply);
        Test.stopTest();

        System.assertEquals(r.threadId, [
            SELECT Email_Thread__c FROM RFP_Email_Message__c WHERE Id = :message.Id
        ].Email_Thread__c);
    }

    // ---------- replies ----------

    @IsTest
    static void repliesNeverDuplicateLeadProductOrAcknowledgement() {
        insertProduct();
        String email = 'reply@zq-reply.example.com';
        List<Object> same = new List<Object>{ line('Zqtestolium', '10 mg', 5) };
        Received first = receive(null, email, answer('RFP', 'Ravi', 'Iyer', same));
        Id leadId = getRequest(first.requestId).Lead__c;

        Test.startTest();
        receive(first, email, answer('RFP', null, null, same));
        receive(first, email, answer('RFP', null, null,
            new List<Object>{ line('Zqadditionalium', null, 2) }));
        Test.stopTest();

        System.assertEquals(leadId, getRequest(first.requestId).Lead__c);
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Email = :email]);
        System.assertEquals(2, enquiries(first.requestId).size(),
            'The repeated product is reused; the additional product is added.');
        System.assertEquals(1, RFP_CustomerMatchingService.leadAckSubjects.size());
    }

    // ---------- resolution and conversion ----------

    @IsTest
    static void conversionNeedsResolutionAndAddsOnlyAcceptedProducts() {
        Product2 product = insertProduct();
        Received r = receive(null, 'convert@zq-convert.example.com',
            answer('RFP', 'Conv', 'Ert', new List<Object>{
                line('Zqtestolium', '10 mg', 4), line('Zqrejectium', null, 6) }));
        Id leadId = getRequest(r.requestId).Lead__c;

        Test.startTest();
        System.assertEquals(false, convert(leadId).isSuccess(),
            'An open unmatched product must block conversion.');

        Product_Enquiry__c open = [
            SELECT Id FROM Product_Enquiry__c
            WHERE RFP_Request__c = :r.requestId AND Match_Status__c = 'Unmatched'
        ];
        open.Unmatched_Status__c = 'Rejected';
        update open;

        Database.LeadConvertResult converted = convert(leadId);
        Test.stopTest();

        System.assertEquals(true, converted.isSuccess(), String.valueOf(converted.getErrors()));
        List<OpportunityLineItem> lines = [
            SELECT Product2Id, Quantity FROM OpportunityLineItem
            WHERE OpportunityId = :converted.getOpportunityId()
        ];
        System.assertEquals(1, lines.size(), 'The rejected product must not be added.');
        System.assertEquals(product.Id, lines[0].Product2Id);
        System.assertEquals(4, lines[0].Quantity);
    }

    @IsTest
    static void resolvedProductBecomesMatched() {
        Product2 product = insertProduct();
        Received r = receive(null, 'resolve@zq-resolve.example.com',
            answer('RFP', 'Re', 'Solve', new List<Object>{ line('Zqtestolium typo', null, 4) }));
        Product_Enquiry__c pe = enquiries(r.requestId)[0];
        System.assertEquals('Unmatched', pe.Match_Status__c);

        Test.startTest();
        update new Product_Enquiry__c(
            Id = pe.Id, Product__c = product.Id, Unmatched_Status__c = 'Resolved');
        Test.stopTest();

        System.assertEquals('Matched', enquiries(r.requestId)[0].Match_Status__c);
    }

    // ---------- classification ----------

    @IsTest
    static void quotationAndInquiryAreTreatedAsRfp() {
        Map<String, String> expected = new Map<String, String>{
            'RFP' => 'RFP', 'Quotation' => 'RFP', 'inquiry' => 'RFP',
            'Request for Proposal (RFP)' => 'RFP',
            'Normal' => 'Normal', 'Need Info' => 'Need Info'
        };
        for (String type : expected.keySet()) {
            RFP_JSONParser.ParserInput input = new RFP_JSONParser.ParserInput();
            input.extractedJSON = answer(type, null, null, new List<Object>());
            RFP_JSONParser.ParserOutput output = RFP_JSONParser.parseJSON(
                new List<RFP_JSONParser.ParserInput>{ input })[0];
            System.assertEquals(true, output.parseSuccess);
            System.assertEquals(expected.get(type), output.enquiryType);
        }
    }

    // ---------- capture ----------

    @IsTest
    static void documentIsPreferredToSignatureImage() {
        Messaging.InboundEmail email = inbound('<files@zq.example.com>');
        List<Messaging.InboundEmail.BinaryAttachment> files =
            new List<Messaging.InboundEmail.BinaryAttachment>();
        for (String name : new List<String>{ 'rfq.pdf', 'signature-logo.png' }) {
            Messaging.InboundEmail.BinaryAttachment file =
                new Messaging.InboundEmail.BinaryAttachment();
            file.fileName = name;
            // The image is the larger file on purpose.
            file.body = Blob.valueOf(name.endsWith('png') ? 'x'.repeat(500) : 'x');
            files.add(file);
        }
        email.binaryAttachments = files;

        Test.startTest();
        RFP_Email_Message__c message = capture(email);
        Test.stopTest();

        System.assertEquals(2, message.Attachment_Count__c);
        System.assertEquals(true, message.Attachments_Read__c);

        RFP_AttachmentSelector.Input input = new RFP_AttachmentSelector.Input();
        input.emailMessageId = message.Id;
        Id documentId = RFP_AttachmentSelector.pickAttachment(
            new List<RFP_AttachmentSelector.Input>{ input })[0].documentId;
        System.assertEquals('rfq.pdf',
            [SELECT Title FROM ContentDocument WHERE Id = :documentId].Title);
    }

    @IsTest
    static void emailWithoutSavedFileSelectsNothing() {
        RFP_Email_Message__c message = newMessage(insertThread('n@zq.example.com').Id, 'New');
        insert message;
        RFP_AttachmentSelector.Input input = new RFP_AttachmentSelector.Input();
        input.emailMessageId = message.Id;
        System.assertEquals(null, RFP_AttachmentSelector.pickAttachment(
            new List<RFP_AttachmentSelector.Input>{ input })[0].documentId);
    }

    @IsTest
    static void autoReplyHeaderIsIgnored() {
        Messaging.InboundEmail email = inbound('<auto@zq.example.com>');
        Messaging.InboundEmail.Header header = new Messaging.InboundEmail.Header();
        header.name = 'Auto-Submitted';
        header.value = 'auto-replied';
        email.headers = new List<Messaging.InboundEmail.Header>{ header };

        RFP_Email_Message__c message = capture(email);
        System.assertEquals('Ignored', message.Processing_Status__c);
        System.assertNotEquals(null, message.Ignore_Reason__c);
    }

    @IsTest
    static void captureFailureIsVisible() {
        RFP_EmailServiceHandler.failCaptureInTest = true;
        RFP_Email_Message__c message = capture(inbound('<fail@zq.example.com>'));
        System.assertEquals('Error', message.Processing_Status__c);
        System.assert(message.Last_Error__c.contains('Forced test failure'));
        System.assertEquals(1, logCount('ERR-' + message.Id, 'Failed'));
    }

    // ---------- processing, retry and failures ----------

    @IsTest
    static void onlyNewMessagesAreExtractedOneAtATime() {
        Id threadId = insertThread('q@zq.example.com').Id;
        RFP_Email_Message__c fresh = newMessage(threadId, 'New');
        RFP_Email_Message__c away = newMessage(threadId, 'New');
        away.Subject__c = 'Out of office: RFQ';
        insert new List<RFP_Email_Message__c>{ fresh, away };

        RecordingExtractor extractor = new RecordingExtractor();
        RFP_EmailProcessingQueueable.testExtractor = extractor;
        new RFP_EmailProcessingQueueable(new List<Id>{ fresh.Id, away.Id }).execute(null);
        new RFP_EmailProcessingQueueable(new List<Id>{ away.Id }).execute(null);

        System.assertEquals(new List<Id>{ fresh.Id }, extractor.extracted);
        System.assertEquals('Ignored', [
            SELECT Processing_Status__c FROM RFP_Email_Message__c WHERE Id = :away.Id
        ].Processing_Status__c);
    }

    @IsTest
    static void oneJobPerThreadAndProcessedMessagesAreSkipped() {
        Id threadA = insertThread('a@zq.example.com').Id;
        Id threadB = insertThread('b@zq.example.com').Id;
        List<RFP_Email_Message__c> messages = new List<RFP_Email_Message__c>{
            newMessage(threadA, 'New'), newMessage(threadA, 'New'),
            newMessage(threadB, 'New'), newMessage(threadB, 'Processed')
        };
        insert messages;

        List<RFP_Email_Received__e> events = new List<RFP_Email_Received__e>();
        for (RFP_Email_Message__c m : messages) {
            events.add(new RFP_Email_Received__e(Email_Message_Id__c = m.Id));
        }
        events.add(new RFP_Email_Received__e(Email_Message_Id__c = 'not-an-id'));

        Test.startTest();
        Integer before = Limits.getQueueableJobs();
        RFP_EmailEventHandler.handle(events);
        System.assertEquals(2, Limits.getQueueableJobs() - before);
        Test.stopTest();
    }

    @IsTest
    static void aiFailureIsRetriedThenMarkedAsError() {
        RFP_Email_Message__c message = newMessage(insertThread('f@zq.example.com').Id, 'New');
        insert message;
        List<Id> ids = new List<Id>{ message.Id };

        Test.startTest();
        RFP_EmailProcessingQueueable.recordFailure(ids, 'AI unavailable');
        message = [SELECT Processing_Status__c, Retry_Count__c
                   FROM RFP_Email_Message__c WHERE Id = :message.Id];
        System.assertEquals('New', message.Processing_Status__c);
        System.assertEquals(1, message.Retry_Count__c);
        System.assertEquals(1, Limits.getQueueableJobs(), 'A retry must be queued.');

        for (Integer i = 1; i < RFP_EmailProcessingQueueable.MAX_ATTEMPTS; i++) {
            RFP_EmailProcessingQueueable.recordFailure(ids, 'AI unavailable');
        }
        Test.stopTest();

        message = [SELECT Processing_Status__c, Last_Error__c
                   FROM RFP_Email_Message__c WHERE Id = :message.Id];
        System.assertEquals('Error', message.Processing_Status__c);
        System.assertEquals('AI unavailable', message.Last_Error__c);
        System.assertEquals(1, logCount('ERR-' + message.Id, 'Failed'));
    }

    @IsTest
    static void productFailureIsLogged() {
        RFP_Request__c request = new RFP_Request__c();
        insert request;
        RFP_ProductEnquiryProcessor.ProcessorInput input =
            new RFP_ProductEnquiryProcessor.ProcessorInput();
        input.extractedJSON = '{not json';
        input.rfpRequestId = request.Id;

        RFP_ProductEnquiryProcessor.ProcessorOutput output =
            RFP_ProductEnquiryProcessor.processProducts(
                new List<RFP_ProductEnquiryProcessor.ProcessorInput>{ input })[0];

        System.assertEquals(false, output.success);
        System.assertEquals(1, logCount('ERR-' + request.Id, 'Failed'));
    }

    // A rejected address stands in for a delivery failure, which cannot be
    // produced in a test: the Lead must be kept and the attempt recorded.
    @IsTest
    static void unsendableAcknowledgementIsRecordedAndKeepsTheLead() {
        Lead lead = new Lead(LastName = 'NoMail', Company = 'Zq NoMail Co',
            Email = 'nomail@zq-nomail.example.com', LeadSource = 'RFP');
        insert lead;
        lead.Email = null;
        update lead;
        RFP_Request__c request = new RFP_Request__c(Lead__c = lead.Id);
        insert request;

        RFP_CustomerMatchingService.sendLeadAcknowledgements(new Set<Id>{ request.Id });

        System.assertEquals(1, logCount('LEADACK-' + request.Id, 'Skipped'));
        System.assertEquals(null, getRequest(request.Id).Ack_Sent_At__c);
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Id = :lead.Id]);
    }

    @IsTest
    static void customerMatchingIsBulkSafe() {
        List<RFP_Request__c> requests = new List<RFP_Request__c>();
        for (Integer i = 0; i < 8; i++) {
            requests.add(new RFP_Request__c(
                Requester_Last_Name__c = 'Bulk' + i,
                Requester_Email__c = 'bulk' + i + '@zq-bulk.example.com',
                Company_Name__c = 'Zq Bulk ' + i));
        }
        insert requests;

        List<RFP_CustomerMatchingService.MatchingInput> inputs =
            new List<RFP_CustomerMatchingService.MatchingInput>();
        for (RFP_Request__c r : requests) {
            RFP_CustomerMatchingService.MatchingInput input =
                new RFP_CustomerMatchingService.MatchingInput();
            input.rfpRequestId = r.Id;
            inputs.add(input);
        }

        Test.startTest();
        RFP_CustomerMatchingService.matchCustomers(inputs);
        Integer queries = Limits.getQueries();
        Test.stopTest();

        System.assertEquals(8,
            [SELECT COUNT() FROM Lead WHERE Email LIKE 'bulk%@zq-bulk.example.com']);
        System.assert(queries < 40, 'Queries must not grow per request: ' + queries);
    }
}