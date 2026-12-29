/** Customer matching, capture, consolidation, acknowledgement and parsing scenarios. */
@IsTest
private class RFP_CustomerScenarioTest {

    private static Integer counter = 0;

    private static Account insertAccount(String name) {
        Account a = new Account(Name = name);
        insert a;
        return a;
    }

    private static Contact insertContact(Id accountId, String email) {
        counter++;
        Contact c = new Contact(FirstName = 'Zq' + counter, LastName = 'Person' + counter,
            Email = email, AccountId = accountId);
        insert c;
        return c;
    }

    private static Opportunity insertOpportunity(String name, Id accountId, Boolean closed) {
        Opportunity o = new Opportunity(Name = name, AccountId = accountId,
            StageName = closed
                ? [SELECT MasterLabel FROM OpportunityStage
                   WHERE IsClosed = true AND IsWon = false AND IsActive = true LIMIT 1].MasterLabel
                : 'Prospecting',
            CloseDate = Date.today().addDays(10));
        insert o;
        return o;
    }

    private static RFP_Email_Thread__c insertThread(String email) {
        counter++;
        RFP_Email_Thread__c t = new RFP_Email_Thread__c(Thread_Key__c = 'ZQS:' + counter,
            Normalized_Subject__c = 'zq ' + counter, Requester_Email__c = email,
            First_Message_At__c = System.now(), Last_Message_At__c = System.now());
        insert t;
        return t;
    }

    private static RFP_Email_Message__c insertMessage(Id threadId, String json) {
        counter++;
        RFP_Email_Message__c m = new RFP_Email_Message__c(Email_Thread__c = threadId,
            Message_Id__c = '<zq-scenario-' + counter + '@example.com>',
            Direction__c = 'Inbound', From_Address__c = 'buyer@zq-s.example.com',
            Subject__c = 'RFQ', Body_Text__c = 'x', Processing_Status__c = 'Processed',
            Extracted_JSON__c = json);
        insert m;
        return m;
    }

    private static List<RFP_CustomerMatchingService.MatchingOutput> match(
        List<Id> requestIds, Id messageId
    ) {
        List<RFP_CustomerMatchingService.MatchingInput> inputs =
            new List<RFP_CustomerMatchingService.MatchingInput>();
        for (Id requestId : requestIds) {
            RFP_CustomerMatchingService.MatchingInput i =
                new RFP_CustomerMatchingService.MatchingInput();
            i.rfpRequestId = requestId;
            i.sourceMessageId = messageId;
            inputs.add(i);
        }
        return RFP_CustomerMatchingService.matchCustomers(inputs);
    }

    private static Integer logCount(String correlationId, String status) {
        return [SELECT COUNT() FROM RFP_Processing_Event__c
                WHERE Correlation_Id__c = :correlationId AND Status__c = :status];
    }

    // ---------- customer matching ----------

    @IsTest
    static void leadNameAndCompanyFallbacks() {
        List<RFP_Request__c> r = new List<RFP_Request__c>{
            new RFP_Request__c(Requester_Name__c = 'Anna Maria Lopez',
                Requester_Email__c = 'anna@zqacme.co.uk'),
            new RFP_Request__c(Requester_Name__c = 'Cher',
                Requester_Email__c = 'zq.cher.test@gmail.com'),
            new RFP_Request__c(Requester_First_Name__c = 'Solo',
                Requester_Email__c = 'solo@zqsolo.com'),
            new RFP_Request__c(Requester_Last_Name__c = 'Phoneonly'),
            new RFP_Request__c()
        };
        insert r;

        List<RFP_CustomerMatchingService.MatchingOutput> out = match(new List<Id>{
            r[0].Id, r[1].Id, r[2].Id, r[3].Id, r[4].Id }, null);

        Map<Id, RFP_Request__c> saved = new Map<Id, RFP_Request__c>([
            SELECT Lead__r.FirstName, Lead__r.LastName, Lead__r.Company
            FROM RFP_Request__c WHERE Id IN :r]);
        System.assertEquals('Anna', saved.get(r[0].Id).Lead__r.FirstName);
        System.assertEquals('Maria Lopez', saved.get(r[0].Id).Lead__r.LastName);
        System.assertEquals('Zqacme', saved.get(r[0].Id).Lead__r.Company);
        System.assertEquals('Cher', saved.get(r[1].Id).Lead__r.LastName);
        System.assertEquals('Individual', saved.get(r[1].Id).Lead__r.Company);
        System.assertEquals('Solo', saved.get(r[2].Id).Lead__r.LastName);
        System.assertEquals('Zqsolo', saved.get(r[2].Id).Lead__r.Company);
        System.assertEquals('Individual', saved.get(r[3].Id).Lead__r.Company);
        System.assertEquals(null, saved.get(r[4].Id).Lead__c);
        System.assert(out[4].message.startsWith('No Lead created'));
        System.assertEquals(1, logCount('LEADACK-' + r[3].Id, 'Skipped'));
    }

    @IsTest
    static void followUpAfterConversionUsesTheConvertedRecords() {
        Lead lead = new Lead(LastName = 'Follow', Company = 'Zq Follow Co',
            Email = 'follow@zq-follow.example.com', LeadSource = 'Web');
        insert lead;
        RFP_Request__c r = new RFP_Request__c(Lead__c = lead.Id);
        insert r;
        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(lead.Id);
        lc.setConvertedStatus(
            [SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);
        Database.LeadConvertResult converted = Database.convertLead(lc);
        update new RFP_Request__c(Id = r.Id, Contact__c = null, Account__c = null,
            Opportunity__c = null);

        System.assertEquals(true, match(new List<Id>{ r.Id }, null)[0].success);

        r = [SELECT Contact__c, Account__c, Opportunity__c FROM RFP_Request__c WHERE Id = :r.Id];
        System.assertEquals(converted.getContactId(), r.Contact__c);
        System.assertEquals(converted.getAccountId(), r.Account__c);
        System.assertEquals(converted.getOpportunityId(), r.Opportunity__c);
    }

    @IsTest
    static void followUpOnClosedOpportunityFindsOrCreatesAnOpenOne() {
        List<Account> accounts = new List<Account>{
            new Account(Name = 'Zq Closed Alpha Ltd'), new Account(Name = 'Zq Closed Bravo Ltd'),
            new Account(Name = 'Zq Closed Cairo Ltd') };
        insert accounts;
        List<Contact> contacts = new List<Contact>();
        List<Opportunity> closed = new List<Opportunity>();
        for (Integer i = 0; i < 3; i++) {
            contacts.add(insertContact(accounts[i].Id, 'closed' + i + '@zq-closed.example.com'));
            closed.add(insertOpportunity('Zq closed ' + i, accounts[i].Id, true));
        }
        Opportunity orphan = insertOpportunity('Zq closed orphan', null, true);
        Opportunity openByContact = insertOpportunity('Zq open contact', accounts[0].Id, false);
        insert new OpportunityContactRole(
            OpportunityId = openByContact.Id, ContactId = contacts[0].Id);
        Opportunity openByAccount = insertOpportunity('Zq open account', accounts[1].Id, false);

        List<RFP_Request__c> r = new List<RFP_Request__c>{
            new RFP_Request__c(Contact__c = contacts[0].Id, Account__c = accounts[0].Id,
                Opportunity__c = closed[0].Id),
            new RFP_Request__c(Contact__c = contacts[1].Id, Account__c = accounts[1].Id,
                Opportunity__c = closed[1].Id),
            // No Account: taken from the closed Opportunity.
            new RFP_Request__c(Contact__c = contacts[2].Id, Opportunity__c = closed[2].Id),
            new RFP_Request__c(Opportunity__c = orphan.Id)
        };
        insert r;
        Product2 product = new Product2(Name = 'Zqclosium 5 mg', IsActive = true);
        insert product;
        RFP_Email_Message__c message =
            insertMessage(insertThread('closed2@zq-closed.example.com').Id, null);
        Product_Enquiry__c pe = new Product_Enquiry__c(RFP_Request__c = r[2].Id,
            Opportunity__c = closed[2].Id, Product__c = product.Id, Match_Status__c = 'Matched',
            Product_Name_Raw__c = 'Zqclosium 5 mg', Quantity__c = 5, Source_Message__c = message.Id);
        insert pe;

        Test.startTest();
        match(new List<Id>{ r[0].Id, r[1].Id, r[2].Id, r[3].Id }, message.Id);
        Test.stopTest();

        Map<Id, RFP_Request__c> saved = new Map<Id, RFP_Request__c>([
            SELECT Opportunity__c, Opportunity__r.IsClosed, Account__c
            FROM RFP_Request__c WHERE Id IN :r]);
        System.assertEquals(openByContact.Id, saved.get(r[0].Id).Opportunity__c);
        System.assertEquals(openByAccount.Id, saved.get(r[1].Id).Opportunity__c);
        System.assertEquals(accounts[2].Id, saved.get(r[2].Id).Account__c);
        System.assertEquals(false, saved.get(r[2].Id).Opportunity__r.IsClosed);
        System.assertEquals(orphan.Id, saved.get(r[3].Id).Opportunity__c);

        Id createdId = saved.get(r[2].Id).Opportunity__c;
        System.assertEquals(1, [SELECT COUNT() FROM OpportunityContactRole
            WHERE OpportunityId = :createdId AND ContactId = :contacts[2].Id]);
        System.assertEquals(1,
            [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :createdId]);
        System.assertEquals(createdId,
            [SELECT Opportunity__c FROM Product_Enquiry__c WHERE Id = :pe.Id].Opportunity__c);
    }

    @IsTest
    static void contactRoleOpportunityIsPreferredAndMissingRecordsAreReported() {
        Account home = insertAccount('Zq Home Ltd');
        Contact known = insertContact(home.Id, 'role@zq-role.example.com');
        Opportunity other =
            insertOpportunity('Zq role', insertAccount('Zq Elsewhere Ltd').Id, false);
        insert new OpportunityContactRole(OpportunityId = other.Id, ContactId = known.Id);
        insertContact(null, 'noaccount@zq-role.example.com');
        List<RFP_Request__c> r = new List<RFP_Request__c>{
            new RFP_Request__c(Requester_Email__c = 'ROLE@zq-role.example.com'),
            new RFP_Request__c(Requester_Email__c = 'noaccount@zq-role.example.com'),
            new RFP_Request__c()
        };
        insert r;
        delete r[2];

        List<RFP_CustomerMatchingService.MatchingOutput> out =
            match(new List<Id>{ r[0].Id, r[1].Id, r[2].Id, null }, null);

        System.assertEquals(other.Id,
            [SELECT Opportunity__c FROM RFP_Request__c WHERE Id = :r[0].Id].Opportunity__c);
        System.assert(out[1].message.contains('No open Opportunity found'));
        System.assertEquals('RFP Request was not found.', out[2].message);
        System.assertEquals('RFP Request ID is missing.', out[3].message);
        System.assertEquals(0,
            [SELECT COUNT() FROM Lead WHERE Email LIKE '%@zq-role.example.com']);
    }

    @IsTest
    static void leadAcknowledgementUsesThreadAddressAndSkipsOwnMailbox() {
        Lead lead = new Lead(FirstName = 'Ann', LastName = 'Ack', Company = 'Zq Ack Co',
            Email = 'ann@zq-ack.example.com', LeadSource = 'RFP');
        insert lead;
        RFP_Request__c byThread = new RFP_Request__c(Lead__c = lead.Id,
            Email_Thread__c = insertThread('thread@zq-ack.example.com').Id);
        insert byThread;
        List<OrgWideEmailAddress> own = [SELECT Address FROM OrgWideEmailAddress LIMIT 1];
        RFP_Request__c toOwn = new RFP_Request__c(Lead__c = lead.Id,
            Requester_Email__c = own.isEmpty() ? 'not-used@zq.example.com' : own[0].Address);
        insert toOwn;

        RFP_CustomerMatchingService.sendLeadAcknowledgements(new Set<Id>());
        RFP_CustomerMatchingService.sendLeadAcknowledgements(
            new Set<Id>{ byThread.Id, toOwn.Id });
        RFP_CustomerMatchingService.sendLeadAcknowledgements(new Set<Id>{ byThread.Id });

        System.assertEquals(1, logCount('LEADACK-' + byThread.Id, 'Success'));
        if (!own.isEmpty()) {
            System.assertEquals(1, logCount('LEADACK-' + toOwn.Id, 'Skipped'));
            System.assertEquals(1, RFP_CustomerMatchingService.leadAckSubjects.size());
        }
    }

    // ---------- outcome acknowledgement ----------

    private static RFP_Email_Message__c rejectProduct(String contactEmail, Boolean closed) {
        Account a = insertAccount('Zq Outcome ' + (++counter) + ' Ltd');
        Contact c = insertContact(a.Id, contactEmail);
        Opportunity o = insertOpportunity('Zq outcome ' + counter, a.Id, closed);
        RFP_Request__c r = new RFP_Request__c(
            Contact__c = c.Id, Account__c = a.Id, Opportunity__c = o.Id);
        insert r;
        RFP_Email_Message__c m = insertMessage(insertThread('o@zq-out.example.com').Id, null);
        Product_Enquiry__c pe = new Product_Enquiry__c(RFP_Request__c = r.Id,
            Opportunity__c = o.Id, Match_Status__c = 'Unmatched', Source_Message__c = m.Id,
            Product_Name_Raw__c = 'Zqoutcomium', Unit__c = 'KG');
        insert pe;
        pe.Unmatched_Status__c = 'Rejected';
        update pe;
        return m;
    }

    @IsTest
    static void outcomeAcknowledgementIsSentOnceAndSkippedWhenNotPossible() {
        RFP_Email_Message__c sent = rejectProduct('outcome@zq-out.example.com', false);
        RFP_Email_Message__c noEmail = rejectProduct(null, false);
        RFP_Email_Message__c closed = rejectProduct('closed@zq-out.example.com', true);
        RFP_EnquiryAcknowledgementService.sendForMessages(new Set<Id>{ sent.Id });
        RFP_EnquiryAcknowledgementService.sendForMessages(new Set<Id>());
        RFP_EnquiryAcknowledgementService.sendAcknowledgements(new Map<Id, Id>());

        System.assertEquals(1, logCount('ACK-' + sent.Id, 'Success'));
        System.assertEquals(1, logCount('ACK-' + noEmail.Id, 'Skipped'));
        System.assertEquals(0, logCount('ACK-' + closed.Id, 'Success'));

        List<OrgWideEmailAddress> own = [SELECT Address FROM OrgWideEmailAddress LIMIT 1];
        if (!own.isEmpty()) {
            RFP_Email_Message__c toOwn = rejectProduct(own[0].Address, false);
            System.assertEquals(0, logCount('ACK-' + toOwn.Id, 'Success'));
        }
    }

    // ---------- consolidation ----------

    @IsTest
    static void consolidationReadsValidAnswersAndReportsProblems() {
        Id goodThread = insertThread('good@zq-con.example.com').Id;
        insertMessage(goodThread, null);
        insertMessage(goodThread, '[1]');
        insertMessage(goodThread, '{broken');
        insertMessage(goodThread, '{"customer_details":{"first_name":"null","last_name":"Rao",' +
            '"phone":"+91 9000000000"},"company_details":{"company_name":"Zq Con",' +
            '"address":"1 Test Road"}}');
        Id longThread = insertThread('long@zq-con.example.com').Id;
        insertMessage(longThread, '{"company_details":{"company_name":"' + 'x'.repeat(300) + '"}}');
        List<RFP_Request__c> r = new List<RFP_Request__c>{
            new RFP_Request__c(Email_Thread__c = goodThread),
            new RFP_Request__c(Email_Thread__c = longThread),
            new RFP_Request__c(Email_Thread__c = insertThread('empty@zq-con.example.com').Id),
            new RFP_Request__c(), new RFP_Request__c()
        };
        insert r;
        delete r[4];
        List<RFP_CustomerDataConsolidationService.ConsolidationInput> inputs =
            new List<RFP_CustomerDataConsolidationService.ConsolidationInput>();
        for (RFP_Request__c request : r) {
            RFP_CustomerDataConsolidationService.ConsolidationInput i =
                new RFP_CustomerDataConsolidationService.ConsolidationInput();
            i.rfpRequestId = request.Id;
            inputs.add(i);
        }
        inputs.add(new RFP_CustomerDataConsolidationService.ConsolidationInput());

        List<RFP_CustomerDataConsolidationService.ConsolidationOutput> out =
            RFP_CustomerDataConsolidationService.consolidate(inputs);

        System.assertEquals(true, out[0].success);
        RFP_Request__c saved = [
            SELECT Requester_First_Name__c, Requester_Last_Name__c, Requester_Phone__c,
                   Address__c, Requester_Email__c FROM RFP_Request__c WHERE Id = :r[0].Id];
        System.assertEquals(null, saved.Requester_First_Name__c, 'No literal null.');
        System.assertEquals('Rao', saved.Requester_Last_Name__c);
        System.assertNotEquals(null, saved.Requester_Phone__c);
        System.assertEquals('1 Test Road', saved.Address__c);
        System.assertEquals('good@zq-con.example.com', saved.Requester_Email__c);
        System.assert(out[1].message.startsWith('Customer data consolidation failed'));
        System.assert(out[2].message.contains('No usable extracted'));
        System.assert(out[3].message.startsWith('Original sender email is missing'));
        System.assertEquals('RFP Request was not found.', out[4].message);
        System.assertEquals('RFP Request ID is missing.', out[5].message);
        System.assertEquals(0, RFP_CustomerDataConsolidationService.consolidate(
            new List<RFP_CustomerDataConsolidationService.ConsolidationInput>()).size());
    }

    // ---------- AI answer reader ----------

    @IsTest
    static void parserReadsProductsAndReportsEveryBadAnswer() {
        List<RFP_JSONParser.ParserInput> inputs = new List<RFP_JSONParser.ParserInput>();
        for (String text : new List<String>{
            '{"enquiry_details":{"enquiry_type":"RFP"},"products":["skip",' +
                '{"product_name":"A","strength":"5 mg","dosage_form":"Tablet",' +
                '"unit_of_measurement":"kg","packaging":null,"quantity":2.5},' +
                '{"product_name":"B","quantity":"many"}]}',
            '', '{"enquiry_details":{}}', '{"products":[]}', '[]', '{broken'
        }) {
            RFP_JSONParser.ParserInput i = new RFP_JSONParser.ParserInput();
            i.extractedJSON = text;
            inputs.add(i);
        }

        List<RFP_JSONParser.ParserOutput> out = RFP_JSONParser.parseJSON(inputs);

        System.assertEquals(true, out[0].parseSuccess);
        System.assertEquals(2, out[0].products.size());
        System.assertEquals('A', out[0].products[0].productName);
        System.assertEquals('5 mg', out[0].products[0].strength);
        System.assertEquals(2.5, out[0].products[0].quantity);
        System.assertEquals(null, out[0].products[0].packaging);
        System.assertEquals(null, out[0].products[1].quantity);
        List<String> errors = new List<String>{ null, 'Extracted JSON is empty.',
            'Enquiry type is missing.', 'Enquiry details are missing or invalid.',
            'JSON root must be an object.', 'Unable to parse extracted JSON.' };
        for (Integer i = 1; i < out.size(); i++) {
            System.assertEquals(false, out[i].parseSuccess);
            System.assertEquals(errors[i], out[i].errorMessage);
        }
    }

    // ---------- capture ----------

    private static Messaging.InboundEmail email(String subject, String messageId) {
        Messaging.InboundEmail e = new Messaging.InboundEmail();
        e.fromAddress = 'buyer@zq-cap.example.com';
        e.subject = subject;
        e.messageId = messageId;
        e.plainTextBody = 'Please quote.';
        return e;
    }

    private static void capture(Messaging.InboundEmail e) {
        System.assertEquals(true, new RFP_EmailServiceHandler()
            .handleInboundEmail(e, new Messaging.InboundEnvelope()).success);
    }

    private static Messaging.InboundEmail.TextAttachment text(String name, String body) {
        Messaging.InboundEmail.TextAttachment a = new Messaging.InboundEmail.TextAttachment();
        a.fileName = name;
        a.body = body;
        return a;
    }

    @IsTest
    static void textAndIncompleteAttachmentsAreHandled() {
        insert new RFP_Mailbox__c(Email_Address__c = 'zqbox@zq-cap.example.com');
        Messaging.InboundEmail e = email('Fwd: Zq offer', '<zq-att@example.com>');
        e.ccAddresses = new List<String>{ 'cc@zq-cap.example.com' };
        Messaging.InboundEmail.Header unnamed = new Messaging.InboundEmail.Header();
        Messaging.InboundEmail.Header box = new Messaging.InboundEmail.Header();
        box.name = 'X-RFP-Mailbox';
        box.value = 'zqbox@zq-cap.example.com';
        e.headers = new List<Messaging.InboundEmail.Header>{ unnamed, box };
        e.textAttachments = new List<Messaging.InboundEmail.TextAttachment>{
            text(null, 'one'), text('n'.repeat(260) + '.txt', 'two'), text('empty.txt', null) };
        Messaging.InboundEmail.BinaryAttachment noBody =
            new Messaging.InboundEmail.BinaryAttachment();
        noBody.fileName = 'empty.pdf';
        Messaging.InboundEmail.BinaryAttachment noName =
            new Messaging.InboundEmail.BinaryAttachment();
        noName.body = Blob.valueOf('three');
        e.binaryAttachments =
            new List<Messaging.InboundEmail.BinaryAttachment>{ noBody, noName };

        capture(e);

        RFP_Email_Message__c m = [
            SELECT Id, Attachment_Count__c, Attachments_Read__c, Mailbox__c,
                   Email_Thread__r.Normalized_Subject__c
            FROM RFP_Email_Message__c WHERE Message_Id__c = '<zq-att@example.com>'];
        System.assertEquals(5, m.Attachment_Count__c);
        System.assertEquals(false, m.Attachments_Read__c, 'Two files had no content.');
        System.assertNotEquals(null, m.Mailbox__c);
        System.assertEquals('zq offer', m.Email_Thread__r.Normalized_Subject__c);
        System.assertEquals(3,
            [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :m.Id]);
    }

    @IsTest
    static void repliesKeepOnlyNewTextAndJoinTheThread() {
        capture(email('Zq thread', '<zq-1@example.com>'));
        Messaging.InboundEmail html = email('Re: Zq thread', '<zq-2@example.com>');
        html.plainTextBody = null;
        html.htmlBody = '<div>New text</div><div class="gmail_quote">Old text</div>';
        capture(html);
        Messaging.InboundEmail plain = email('RE: zq thread', '<zq-3@example.com>');
        plain.plainTextBody = 'Newer text\n\n-----Original Message-----\nOld text';
        capture(plain);
        Messaging.InboundEmail big = email(null, null);
        big.plainTextBody = 'x'.repeat(33000);
        capture(big);

        List<RFP_Email_Message__c> m = [
            SELECT Email_Thread__c, Body_Text__c FROM RFP_Email_Message__c
            WHERE Message_Id__c LIKE '<zq-_@example.com>' ORDER BY Message_Id__c];
        System.assertEquals(3, m.size());
        System.assertEquals(m[0].Email_Thread__c, m[1].Email_Thread__c);
        System.assertEquals(m[0].Email_Thread__c, m[2].Email_Thread__c);
        System.assertEquals('<div>New text</div>', m[1].Body_Text__c);
        System.assertEquals('Newer text', m[2].Body_Text__c);
        System.assertEquals(1, [SELECT COUNT() FROM RFP_Email_Message__c
            WHERE Message_Id__c = null AND From_Address__c = 'buyer@zq-cap.example.com']);
    }

    // ---------- processing edges ----------

    @IsTest
    static void emptyInputStartsNothing() {
        System.assertEquals(0, RFP_Pipeline.execute(null, null).size());
        System.assertEquals(0,
            RFP_Pipeline.execute(new Set<Id>{ UserInfo.getUserId() }, null).size());
        RFP_EmailEventHandler.handle(new List<RFP_Email_Received__e>{
            new RFP_Email_Received__e() });
        new RFP_EmailProcessingQueueable(null).execute(null);
        System.assertEquals(0, Limits.getQueueableJobs());

        RFP_Email_Message__c m = insertMessage(insertThread('e@zq.example.com').Id, null);
        update new RFP_Email_Message__c(Id = m.Id, Processing_Status__c = 'New',
            Subject__c = null, From_Address__c = null);
        System.assertEquals(new Set<Id>{ m.Id }, RFP_Pipeline.execute(
            new Set<Id>{ m.Id }, new List<RFP_IStage>{ new RFP_PreCheckStage() }));
        delete m;
        RFP_EmailProcessingQueueable.recordFailure(new List<Id>{ m.Id }, 'gone');
        System.assertEquals(0, Limits.getQueueableJobs(), 'A deleted email is not retried.');
    }
}