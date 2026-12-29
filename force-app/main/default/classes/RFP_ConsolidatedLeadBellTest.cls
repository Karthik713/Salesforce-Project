/**
 * Tests for the consolidated Lead bell of RFP_CustomerMatchingService
 * (sendConsolidatedLeadNotifications): one bell per RFP Request, for a new
 * Lead and for an existing, not converted Lead. receive() runs the same steps,
 * in the same order, as RFP_Email_Extraction_Flow.
 */
@IsTest
private class RFP_ConsolidatedLeadBellTest {

    private static final String PRODUCT = 'Zqbellium 10 mg';
    private static final String TITLE_NEW =
        '\uD83D\uDD14 New Lead Created \u2013 RFP Received';
    private static final String TITLE_EXISTING =
        '\uD83D\uDD14 Existing Lead \u2013 New Products Requested';
    private static final String BULLET = '\u2022 ';
    private static final String DASH = ' \u2013 ';
    private static Integer counter = 0;

    private class Received {
        Id threadId;
        Id requestId;
        Id messageId;
    }

    // ---------- helpers ----------

    private static Map<String, Object> line(String name, String strength, Decimal qty) {
        return new Map<String, Object>{
            'product_name' => name, 'strength' => strength,
            'dosage_form' => null, 'quantity' => qty,
            'unit_of_measurement' => 'kg', 'packaging' => null
        };
    }

    private static String answer(List<Object> lines) {
        return JSON.serialize(new Map<String, Object>{
            'customer_details' => new Map<String, Object>{
                'first_name' => 'Asha', 'last_name' => 'Rao',
                'email' => null, 'phone' => null
            },
            'company_details' => new Map<String, Object>{
                'company_name' => 'Zq Bell Pharma', 'country' => null, 'address' => null
            },
            'enquiry_details' => new Map<String, Object>{
                'enquiry_type' => 'RFP', 'subject' => 'Test', 'description' => null
            },
            'products' => lines
        });
    }

    private static void match(Id requestId, Id messageId) {
        RFP_CustomerMatchingService.MatchingInput m =
            new RFP_CustomerMatchingService.MatchingInput();
        m.rfpRequestId = requestId;
        m.sourceMessageId = messageId;
        RFP_CustomerMatchingService.MatchingOutput matched =
            RFP_CustomerMatchingService.matchCustomers(
                new List<RFP_CustomerMatchingService.MatchingInput>{ m })[0];
        System.assertEquals(true, matched.success, 'Matching: ' + matched.message);
    }

    private static Received receive(Received earlier, String email, String json) {

        Received r = new Received();
        counter++;

        if (earlier == null) {
            RFP_Email_Thread__c t = new RFP_Email_Thread__c(
                Thread_Key__c = 'BELL:' + counter,
                Normalized_Subject__c = 'bell ' + counter,
                Requester_Email__c = email,
                First_Message_At__c = System.now(),
                Last_Message_At__c = System.now()
            );
            insert t;
            r.threadId = t.Id;
            RFP_Request__c request = new RFP_Request__c(Email_Thread__c = r.threadId);
            insert request;
            r.requestId = request.Id;
        } else {
            r.threadId = earlier.threadId;
            r.requestId = earlier.requestId;
        }

        RFP_Email_Message__c message = new RFP_Email_Message__c(
            Email_Thread__c = r.threadId,
            Message_Id__c = '<bell-test-' + counter + '@example.com>',
            Direction__c = 'Inbound',
            From_Address__c = email,
            Subject__c = 'RFQ',
            Body_Text__c = 'Please quote.',
            Processing_Status__c = 'Processed',
            Extracted_JSON__c = json
        );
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
        System.assertEquals(true, processed.success, 'Products: ' + processed.errorMessage);

        match(r.requestId, r.messageId);
        return r;
    }

    // The earlier email's products were saved an hour before the next email.
    private static void ageEnquiries(Id requestId) {
        for (Product_Enquiry__c pe : [
            SELECT Id FROM Product_Enquiry__c WHERE RFP_Request__c = :requestId
        ]) {
            Test.setCreatedDate(pe.Id, System.now().addHours(-1));
        }
    }

    private static RFP_Request__c getRequest(Id requestId) {
        return [
            SELECT Id, Name, Lead__c, Lead__r.Name, Lead__r.Owner.Name
            FROM RFP_Request__c WHERE Id = :requestId
        ];
    }

    private static Integer guardCount(Id messageId) {
        String key = 'LEADNOTIF-' + messageId;
        return [
            SELECT COUNT() FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :key AND Stage__c = 'Notification'
            AND Status__c = 'Success'
        ];
    }

    private static List<String> titles() {
        return RFP_CustomerMatchingService.consolidatedTitles;
    }

    private static List<String> bodies() {
        return RFP_CustomerMatchingService.consolidatedBodies;
    }

    // ---------- Case 1: new Lead ----------

    @IsTest
    static void newLeadGetsOneBellWithEveryProduct() {
        insert new Product2(Name = PRODUCT, IsActive = true);

        Test.startTest();
        Received r = receive(null, 'new.bell@zq-bell.example.com', answer(new List<Object>{
            line('Zqbellium', '10 mg', 5),
            line('Zqmissingol', '250 mg', 2),
            line('Zqabsentine', null, 1)
        }));
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);
        System.assertNotEquals(null, request.Lead__c);

        System.assertEquals(1, titles().size(), 'One bell for the RFP Request.');
        System.assertEquals(TITLE_NEW, titles()[0]);
        String body = bodies()[0];
        System.assert(body.contains('New Lead: ' + request.Lead__r.Name + '\n'), body);
        System.assert(body.contains('RFP Request: ' + request.Name + '\n'), body);
        System.assert(body.contains(
            '\n\n\uD83D\uDCE6 Total Products Requested: 3\n'), body);
        System.assert(body.contains(
            '\n\n\u2705 Matched Products (1)\n' + BULLET + PRODUCT + DASH + '5'), body);
        System.assert(body.contains('\n\n\u26A0\uFE0F Unmatched Products (2)\n'), body);
        System.assert(body.contains(BULLET + 'Zqmissingol 250 mg' + DASH + '2'), body);
        System.assert(body.contains(BULLET + 'Zqabsentine' + DASH + '1'), body);
        System.assert(!body.contains('Assigned to'), 'No owner line: ' + body);
        System.assert(!body.contains('null') && !body.endsWith('\n'), body);
        System.assert(body.length() <= 750, 'Length: ' + body.length());
        System.assertEquals(1, guardCount(r.messageId));

        // The review Tasks stay; the bell per unmatched product is gone.
        List<Product_Enquiry__c> unmatched = [
            SELECT Id FROM Product_Enquiry__c
            WHERE RFP_Request__c = :r.requestId AND Match_Status__c = 'Unmatched'
        ];
        System.assertEquals(2, unmatched.size());
        System.assertEquals(2, [SELECT COUNT() FROM Task WHERE WhatId IN :unmatched]);
        for (Product_Enquiry__c pe : unmatched) {
            System.assert(!RFP_NotificationRecipients.resolved.containsKey(pe.Id),
                'No bell per unmatched product.');
        }
        System.assert(RFP_NotificationRecipients.resolved.get(request.Lead__c)
            .contains(UserInfo.getUserId()));
        System.assertEquals(1, RFP_CustomerMatchingService.leadAckSubjects.size(),
            'The customer acknowledgement is unchanged.');
    }

    @IsTest
    static void newLeadWithoutProductsShowsZero() {
        Test.startTest();
        receive(null, 'empty.bell@zq-bell.example.com', answer(new List<Object>()));
        Test.stopTest();

        System.assertEquals(1, titles().size());
        System.assertEquals(TITLE_NEW, titles()[0]);
        System.assert(bodies()[0].contains('Total Products Requested: 0\n'), bodies()[0]);
        System.assert(bodies()[0].contains('Matched Products (0)\n'), bodies()[0]);
        System.assert(bodies()[0].endsWith('Unmatched Products (0)'), bodies()[0]);
        System.assert(!bodies()[0].contains(BULLET), bodies()[0]);
    }

    // ---------- Case 2: existing Lead ----------

    @IsTest
    static void existingLeadGetsOnlyTheNewProducts() {
        insert new Product2(Name = PRODUCT, IsActive = true);
        insert new Product2(Name = 'Zqsecondium 5 mg', IsActive = true);
        String email = 'again.bell@zq-bell.example.com';

        Received first = receive(null, email,
            answer(new List<Object>{ line('Zqbellium', '10 mg', 5) }));
        ageEnquiries(first.requestId);

        Test.startTest();
        Received second = receive(first, email, answer(new List<Object>{
            line('Zqbellium', '10 mg', 5),          // asked before
            line('Zqsecondium', '5 mg', 3),         // new, in the catalogue
            line('Zqmissingol', '250 mg', 2)        // new, not in the catalogue
        }));
        Test.stopTest();

        RFP_Request__c request = getRequest(second.requestId);
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Email = :email],
            'The Lead is reused.');
        System.assertEquals(3, [SELECT COUNT() FROM Product_Enquiry__c
            WHERE RFP_Request__c = :second.requestId]);

        System.assertEquals(2, titles().size(), 'One bell per email.');
        System.assertEquals(TITLE_EXISTING, titles()[1]);
        String body = bodies()[1];
        System.assert(body.contains('Existing Lead: ' + request.Lead__r.Name + '\n'), body);
        System.assert(body.contains('RFP Request: ' + request.Name + '\n'), body);
        System.assert(body.contains(
            '\n\n\uD83C\uDD95 Newly Added Products: 2\n'), body);
        System.assert(body.contains(
            '\u2705 Newly Matched (1)\n' + BULLET + 'Zqsecondium 5 mg' + DASH + '3'), body);
        System.assert(body.contains('\u26A0\uFE0F Newly Unmatched (1)\n'
            + BULLET + 'Zqmissingol 250 mg' + DASH + '2'), body);
        System.assert(!body.contains('Assigned to'), body);
        System.assert(!body.contains(PRODUCT), 'Asked before: ' + body);
        System.assertEquals(1, guardCount(second.messageId));
    }

    @IsTest
    static void existingLeadWithNothingNewIsNotNotified() {
        insert new Product2(Name = PRODUCT, IsActive = true);
        String email = 'same.bell@zq-bell.example.com';

        Received first = receive(null, email,
            answer(new List<Object>{ line('Zqbellium', '10 mg', 5) }));
        ageEnquiries(first.requestId);

        Test.startTest();
        Received second = receive(first, email,
            answer(new List<Object>{ line('Zqbellium', '10 mg', 5) }));
        Test.stopTest();

        System.assertEquals(1, titles().size(), 'Nothing new: no second bell.');
        System.assertEquals(0, guardCount(second.messageId));
    }

    @IsTest
    static void leadFoundByEmailOnANewThreadIsReused() {
        String email = 'known.bell@zq-bell.example.com';
        Lead known = new Lead(LastName = 'Known', Company = 'Zq Known Co',
            Email = email, LeadSource = 'RFP');
        insert known;

        Test.startTest();
        Received r = receive(null, email,
            answer(new List<Object>{ line('Zqmissingol', '250 mg', 2) }));
        Test.stopTest();

        System.assertEquals(known.Id, getRequest(r.requestId).Lead__c);
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Email = :email]);
        System.assertEquals(1, titles().size());
        System.assertEquals(TITLE_EXISTING, titles()[0]);
        System.assert(bodies()[0].contains('Existing Lead: Known\n'), bodies()[0]);
        System.assert(bodies()[0].contains('Newly Added Products: 1\n'), bodies()[0]);
        System.assert(bodies()[0].contains('Newly Matched (0)\n'), bodies()[0]);
        System.assert(bodies()[0].contains(
            'Newly Unmatched (1)\n' + BULLET + 'Zqmissingol 250 mg'), bodies()[0]);
        System.assertEquals(0, RFP_CustomerMatchingService.leadAckSubjects.size(),
            'An existing Lead still gets no acknowledgement.');
    }

    // ---------- repeated processing ----------

    @IsTest
    static void sameEmailProcessedAgainIsNotNotifiedTwice() {
        Test.startTest();
        Received r = receive(null, 'twice.bell@zq-bell.example.com',
            answer(new List<Object>{ line('Zqmissingol', '250 mg', 2) }));
        match(r.requestId, r.messageId);
        match(r.requestId, r.messageId);
        Test.stopTest();

        System.assertEquals(1, titles().size());
        System.assertEquals(1, guardCount(r.messageId));
    }

    // ---------- length ----------

    @IsTest
    static void longListShowsCompleteNamesAndTheRest() {
        List<Object> lines = new List<Object>();
        for (Integer i = 1; i <= 60; i++) {
            lines.add(line('Zqlongproductname number ' + i, '100 mg', i));
        }

        Test.startTest();
        Received r = receive(null, 'long.bell@zq-bell.example.com', answer(lines));
        Test.stopTest();

        RFP_Request__c request = getRequest(r.requestId);
        String body = bodies()[0];
        System.assert(body.length() <= 750, 'Length: ' + body.length());
        System.assert(body.contains('Total Products Requested: 60\n'), body);
        System.assert(body.contains('Matched Products (0)\n'), body);
        System.assert(body.contains('Unmatched Products (60)\n'), body);
        System.assert(body.endsWith(
            '\n\nOpen ' + request.Name + ' for the complete list.'), body);
        System.assert(!body.contains('Assigned to'), body);

        // Complete product lines only, and the numbers add up.
        Integer shown = 0;
        Integer more = 0;
        for (String textLine : body.split('\n')) {
            if (textLine.startsWith(BULLET)) {
                shown++;
                System.assert(textLine.startsWith(BULLET + 'Zqlongproductname number ')
                    && textLine.contains(' 100 mg' + DASH), 'Cut line: ' + textLine);
            } else if (textLine.startsWith('+ ')) {
                more = Integer.valueOf(textLine.substringBetween('+ ', ' more'));
            }
        }
        System.assert(shown > 5, body);
        System.assertEquals(60, shown + more, body);
    }

    // ---------- recipients ----------

    private static User standardUser(String key) {
        return new User(
            LastName = 'Zq ' + key, Alias = 'zq' + key.left(5),
            Email = key + '@zq-user.example.com',
            Username = key + UserInfo.getOrganizationId() + '@zq-user.example.com',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User'].Id,
            TimeZoneSidKey = 'Asia/Kolkata', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
        );
    }

    // A reply after a reassignment goes to the CURRENT owner, not the earlier one.
    @IsTest
    static void replyAfterReassignmentGoesToTheCurrentOwner() {
        User earlier = standardUser('earlier');
        User current = standardUser('current');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<User>{ earlier, current };
        }
        String email = 'moved.bell@zq-bell.example.com';

        Received first = receive(null, email,
            answer(new List<Object>{ line('Zqmissingol', '250 mg', 2) }));
        Id leadId = getRequest(first.requestId).Lead__c;
        ageEnquiries(first.requestId);
        update new Lead(Id = leadId, OwnerId = earlier.Id);

        Received second = receive(first, email,
            answer(new List<Object>{ line('Zqabsentine', '5 mg', 1) }));
        System.assert(RFP_NotificationRecipients.resolved.get(leadId)
            .contains(earlier.Id), 'The owner at that moment is notified.');
        ageEnquiries(second.requestId);
        update new Lead(Id = leadId, OwnerId = current.Id);

        Test.startTest();
        receive(second, email,
            answer(new List<Object>{ line('Zqthirdol', '1 mg', 4) }));
        Test.stopTest();

        System.assertEquals(3, titles().size(), 'One bell per email.');
        System.assertEquals(TITLE_EXISTING, titles()[2]);
        Set<String> recipients = RFP_NotificationRecipients.resolved.get(leadId);
        System.assert(recipients.contains(current.Id), 'The current owner is notified.');
        System.assert(!recipients.contains(earlier.Id), 'The earlier owner is not.');
        System.assert(bodies()[2].contains('Newly Added Products: 1\n'), bodies()[2]);
        System.assert(bodies()[2].contains(BULLET + 'Zqthirdol 1 mg' + DASH + '4'),
            bodies()[2]);
        System.assert(!bodies()[2].contains('Zqmissingol')
            && !bodies()[2].contains('Zqabsentine'), 'Asked before: ' + bodies()[2]);
    }
}