@IsTest
private class RFP_EmailServiceHandlerTest {

    @IsTest
    static void testNewEmailCapture() {

        Messaging.InboundEmail email =
            new Messaging.InboundEmail();

        email.fromAddress = 'customer@example.com';
        email.toAddresses =
            new List<String>{'rfp@example.com'};
        email.subject = 'Request for Product Quotation';
        email.plainTextBody =
            'We need 500 kg of Product A.';
        email.messageId = '<test-rfp-001@example.com>';
        email.references = new List<String>();

        Messaging.InboundEnvelope envelope =
            new Messaging.InboundEnvelope();

        envelope.fromAddress = 'customer@example.com';
        envelope.toAddress = 'rfp@example.com';

        Test.startTest();

        Messaging.InboundEmailResult result =
            new RFP_EmailServiceHandler().handleInboundEmail(
                email, envelope
            );

        Test.stopTest();

        System.assertEquals(true, result.success);

        List<RFP_Email_Message__c> messages = [
            SELECT Id, Message_Id__c, Processing_Status__c
            FROM RFP_Email_Message__c
            WHERE Message_Id__c = '<test-rfp-001@example.com>'
        ];

        System.assertEquals(
            1,
            messages.size(),
            'One email record should be created.'
        );

        System.assertEquals(
            'New',
            messages[0].Processing_Status__c
        );

        List<RFP_Email_Thread__c> threads = [
            SELECT Id
            FROM RFP_Email_Thread__c
        ];

        System.assertEquals(
            1,
            threads.size(),
            'One email thread should be created.'
        );
    }

    @IsTest
    static void testDuplicateEmail() {

        Messaging.InboundEmail email =
            new Messaging.InboundEmail();

        email.fromAddress = 'customer@example.com';
        email.toAddresses =
            new List<String>{'rfp@example.com'};
        email.subject = 'Request for Product Quotation';
        email.plainTextBody = 'Product A enquiry';
        email.messageId = '<test-rfp-002@example.com>';
        email.references = new List<String>();

        Messaging.InboundEnvelope envelope =
            new Messaging.InboundEnvelope();

        envelope.fromAddress = 'customer@example.com';
        envelope.toAddress = 'rfp@example.com';

        RFP_EmailServiceHandler handler =
            new RFP_EmailServiceHandler();

        Test.startTest();

        handler.handleInboundEmail(email, envelope);
        handler.handleInboundEmail(email, envelope);

        Test.stopTest();

        Integer messageCount = [
            SELECT COUNT()
            FROM RFP_Email_Message__c
            WHERE Message_Id__c = '<test-rfp-002@example.com>'
        ];

        System.assertEquals(
            1,
            messageCount,
            'Duplicate Message-ID must not create another email.'
        );
    }

    // ---- Lead acknowledgement (RFP_CustomerMatchingService) ----

    private static RFP_Request__c makeLeadAckRequest(String email) {
        Lead l = new Lead(
            FirstName = 'Asha', LastName = 'Rao', Company = 'Test Pharma',
            Email = email, LeadSource = 'RFP', Status = 'New'
        );
        insert l;

        RFP_Request__c r = new RFP_Request__c(
            Lead__c = l.Id,
            Requester_Email__c = email,
            Requester_First_Name__c = 'Asha',
            Requester_Last_Name__c = 'Rao'
        );
        insert r;
        return r;
    }

    @IsTest
    static void testLeadAcknowledgementSentOnce() {

        RFP_Request__c r = makeLeadAckRequest('asha@customer-test.com');

        Test.startTest();
        RFP_CustomerMatchingService.sendLeadAcknowledgements(
            new Set<Id>{ r.Id }
        );
        RFP_CustomerMatchingService.sendLeadAcknowledgements(
            new Set<Id>{ r.Id }
        );
        Test.stopTest();

        r = [SELECT Name, Ack_Sent_At__c FROM RFP_Request__c WHERE Id = :r.Id];

        System.assertEquals(1,
            RFP_CustomerMatchingService.leadAckSubjects.size(),
            'Only one acknowledgement must be sent.');
        System.assert(RFP_CustomerMatchingService.leadAckSubjects[0]
            .contains(r.Name));
        System.assertNotEquals(null, r.Ack_Sent_At__c);
    }

    @IsTest
    static void testLeadAcknowledgementSkippedWhenAlreadySent() {

        RFP_Request__c r = makeLeadAckRequest('done@customer-test.com');
        r.Ack_Sent_At__c = System.now();
        update r;

        Test.startTest();
        RFP_CustomerMatchingService.sendLeadAcknowledgements(
            new Set<Id>{ r.Id }
        );
        Test.stopTest();

        System.assertEquals(0,
            RFP_CustomerMatchingService.leadAckSubjects.size());
    }
}