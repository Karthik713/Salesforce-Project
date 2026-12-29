/** Product Enquiry, Opportunity Product, repeat order and product bell scenarios. */
@IsTest
private class RFP_ProductScenarioTest {

    private static Integer counter = 0;

    private class Customer {
        Account account;
        Contact contact;
        Opportunity opp;
        RFP_Request__c request;
        RFP_Email_Message__c message;
    }

    private static Customer insertCustomer() {
        counter++;
        Customer c = new Customer();
        c.account = new Account(Name = 'Zq Product Customer ' + counter + ' Ltd');
        insert c.account;
        c.contact = new Contact(FirstName = 'Zq' + counter, LastName = 'Buyer' + counter,
            Email = 'buyer' + counter + '@zq-prod.example.com', AccountId = c.account.Id);
        insert c.contact;
        c.opp = new Opportunity(Name = 'Zq product opp ' + counter, AccountId = c.account.Id,
            StageName = 'Prospecting', CloseDate = Date.today().addDays(10),
            Pricebook2Id = Test.getStandardPricebookId());
        insert c.opp;
        c.request = new RFP_Request__c(Contact__c = c.contact.Id, Account__c = c.account.Id,
            Opportunity__c = c.opp.Id, Requester_Last_Name__c = 'Buyer' + counter,
            Requester_Email__c = c.contact.Email);
        insert c.request;
        c.message = insertMessage();
        return c;
    }

    private static RFP_Email_Message__c insertMessage() {
        counter++;
        RFP_Email_Thread__c t = new RFP_Email_Thread__c(Thread_Key__c = 'ZQP:' + counter,
            Normalized_Subject__c = 'zq', Requester_Email__c = 'p@zq-prod.example.com',
            First_Message_At__c = System.now(), Last_Message_At__c = System.now());
        insert t;
        RFP_Email_Message__c m = new RFP_Email_Message__c(Email_Thread__c = t.Id,
            Message_Id__c = '<zq-product-' + counter + '@example.com>', Direction__c = 'Inbound',
            Subject__c = 'RFQ', Body_Text__c = 'x', Processing_Status__c = 'Processed');
        insert m;
        return m;
    }

    private static Product2 insertProduct(String name) {
        Product2 p = new Product2(Name = name, IsActive = true);
        insert p;
        return p;
    }

    private static PricebookEntry insertPrice(Id productId, Decimal price, Boolean active) {
        PricebookEntry e = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(),
            Product2Id = productId, UnitPrice = price, IsActive = active);
        insert e;
        return e;
    }

    private static Product_Enquiry__c enquiry(Customer c, Id productId, Decimal quantity) {
        return new Product_Enquiry__c(RFP_Request__c = c.request.Id, Opportunity__c = c.opp.Id,
            Source_Message__c = c.message.Id, Product__c = productId,
            Match_Status__c = productId == null ? 'Unmatched' : 'Matched',
            Product_Name_Raw__c = 'Zq requested', Quantity__c = quantity);
    }

    private static void addProducts(List<Product_Enquiry__c> enquiries) {
        Set<Id> ids = new Map<Id, Product_Enquiry__c>(enquiries).keySet();
        RFP_OpportunityProductHandler.createOpportunityProductsForExisting(ids, ids);
    }

    private static List<OpportunityLineItem> lines(Id oppId) {
        return [SELECT Id, UnitPrice, Product2Id FROM OpportunityLineItem
                WHERE OpportunityId = :oppId ORDER BY UnitPrice];
    }

    private static RFP_ProductEnquiryProcessor.ProcessorInput input(
        String json, Id requestId, Id messageId
    ) {
        RFP_ProductEnquiryProcessor.ProcessorInput i =
            new RFP_ProductEnquiryProcessor.ProcessorInput();
        i.extractedJSON = json;
        i.rfpRequestId = requestId;
        i.sourceMessageId = messageId;
        return i;
    }

    private static RFP_ProductEnquiryProcessor.ProcessorOutput process(
        List<Object> products, Id requestId, Id messageId
    ) {
        RFP_ProductEnquiryProcessor.ProcessorOutput out =
            RFP_ProductEnquiryProcessor.processProducts(
                new List<RFP_ProductEnquiryProcessor.ProcessorInput>{ input(
                    JSON.serialize(new Map<String, Object>{ 'products' => products }),
                    requestId, messageId) })[0];
        System.assertEquals(true, out.success, 'Products: ' + out.errorMessage);
        return out;
    }

    private static Map<String, Object> item(
        String name, String strength, String packaging, Object quantity
    ) {
        return new Map<String, Object>{ 'product_name' => name, 'strength' => strength,
            'packaging' => packaging, 'quantity' => quantity, 'unit_of_measurement' => 'kg' };
    }

    private static List<Product_Enquiry__c> enquiries(Id requestId) {
        return [SELECT Id, Product_Name_Raw__c, Specifications__c, Quantity__c, Product__c,
                       Match_Status__c, Product_Review_Status__c, Opportunity__c,
                       Opportunity_Line_Item_Id__c, RFP_Request__c
                FROM Product_Enquiry__c WHERE RFP_Request__c = :requestId
                ORDER BY Product_Name_Raw__c];
    }

    private static RFP_Request__c insertRequest() {
        RFP_Request__c r = new RFP_Request__c();
        insert r;
        return r;
    }

    // ---------- Product Enquiries ----------

    @IsTest
    static void specificationsShowOnlyAvailableValues() {
        RFP_Request__c r = insertRequest();
        process(new List<Object>{
            item('Zqa', '10 mg', '25 kg drum', 1), item('Zqb', '10 mg', null, 1),
            item('Zqc', 'null', 'bag', 1), item('Zqd', null, 'null', 1)
        }, r.Id, insertMessage().Id);

        List<Product_Enquiry__c> pes = enquiries(r.Id);
        System.assertEquals(4, pes.size());
        System.assertEquals('Strength: 10 mg; Packaging: 25 kg drum', pes[0].Specifications__c);
        System.assertEquals('Strength: 10 mg', pes[1].Specifications__c);
        System.assertEquals('Packaging: bag', pes[2].Specifications__c);
        System.assertEquals(null, pes[3].Specifications__c);

        // Packaging arrives in a later email.
        process(new List<Object>{ item('Zqd', null, 'box', 1) }, r.Id, insertMessage().Id);
        pes = enquiries(r.Id);
        System.assertEquals(4, pes.size());
        System.assertEquals('Packaging: box', pes[3].Specifications__c);
    }

    @IsTest
    static void processingTheSameEmailTwiceCreatesNothingNew() {
        RFP_Request__c r = insertRequest();
        Id messageId = insertMessage().Id;
        process(new List<Object>{ item('Zqtwice', null, null, 5) }, r.Id, messageId);
        process(new List<Object>{ item('Zqtwice', null, null, 5) }, r.Id, messageId);
        process(new List<Object>{ item('Zqtwice', null, null, 9) }, r.Id, messageId);
        process(new List<Object>{ item('Zqtwice', null, null, 9) }, r.Id, null);

        List<Product_Enquiry__c> pes = enquiries(r.Id);
        System.assertEquals(1, pes.size());
        System.assertEquals(9, pes[0].Quantity__c);
        System.assertEquals(1, [SELECT COUNT() FROM RFP_Request__c WHERE Id = :r.Id]);
    }

    @IsTest
    static void sameProductTwiceInOneEmailWithDifferentQuantitiesIsKept() {
        RFP_Request__c r = insertRequest();
        process(new List<Object>{ item('Zqsplit', null, null, 5),
            item('Zqsplit', null, null, 5), item('Zqsplit', null, null, 7) },
            r.Id, insertMessage().Id);
        System.assertEquals(2, enquiries(r.Id).size());
    }

    @IsTest
    static void invalidAnswersAreReportedAndUnusableLinesSkipped() {
        RFP_Request__c gone = insertRequest();
        delete gone;
        RFP_Request__c r = insertRequest();
        List<RFP_ProductEnquiryProcessor.ProcessorOutput> out =
            RFP_ProductEnquiryProcessor.processProducts(
                new List<RFP_ProductEnquiryProcessor.ProcessorInput>{
                    input('', r.Id, null), input('{"products":[]}', gone.Id, null),
                    input('{"products":"none"}', r.Id, null),
                    input('{"products":["x",{"product_name":null},' +
                        '{"product_name":"Zqbad","quantity":"many"},' +
                        '{"product_name":"Zqblank"}]}', r.Id, insertMessage().Id) });

        System.assertEquals('Extracted JSON or RFP Request ID is missing.', out[0].errorMessage);
        System.assertEquals('RFP Request was not found.', out[1].errorMessage);
        System.assertEquals('Products array is missing or invalid.', out[2].errorMessage);
        System.assertEquals(2, out[3].createdPECount);
        System.assertEquals(null, enquiries(r.Id)[0].Quantity__c);
        System.assertEquals(0, RFP_ProductEnquiryProcessor.processProducts(
            new List<RFP_ProductEnquiryProcessor.ProcessorInput>()).size());
        System.assertEquals('', RFP_ProductEnquiryProcessor.normalizeName(null));
        System.assertEquals(null, RFP_ProductEnquiryProcessor.buildFullName(null, '5 mg'));
        System.assertEquals('Zq', RFP_ProductEnquiryProcessor.buildFullName('Zq', '--'));
    }

    @IsTest
    static void ambiguousProductsNeedReview() {
        insertProduct('Zqdupium 10 mg');
        insertProduct('ZQDUPIUM 10mg');
        RFP_Request__c r = insertRequest();
        process(new List<Object>{ item('Zqdupium', '10 mg', null, 1),
            item('Zqdupium', null, null, 1) }, r.Id, insertMessage().Id);

        for (Product_Enquiry__c pe : enquiries(r.Id)) {
            System.assertEquals('Unmatched', pe.Match_Status__c);
            System.assertEquals('Pending Review', pe.Product_Review_Status__c);
        }
    }

    @IsTest
    static void productAddedToCatalogueLaterIsMatchedAndAdded() {
        Customer c = insertCustomer();
        RFP_Request__c r = insertRequest();
        process(new List<Object>{ item('Zqlaterium', null, null, 5) }, r.Id, c.message.Id);
        insertProduct('Zqlaterium');
        update new RFP_Request__c(Id = r.Id, Opportunity__c = c.opp.Id,
            Contact__c = c.contact.Id, Account__c = c.account.Id);

        process(new List<Object>{ item('Zqlaterium', null, null, 5) }, r.Id, insertMessage().Id);

        Product_Enquiry__c pe = enquiries(r.Id)[0];
        System.assertEquals('Matched', pe.Match_Status__c);
        System.assertEquals(c.opp.Id, pe.Opportunity__c);
        System.assertNotEquals(null, pe.Opportunity_Line_Item_Id__c);
        System.assertEquals(1, lines(c.opp.Id).size());
    }

    @IsTest
    static void missingRequestIsFilledOnlyWhenUnambiguous() {
        Customer c = insertCustomer();
        Lead one = new Lead(LastName = 'One', Company = 'Zq One Co',
            Email = 'one@zq-one.example.com', LeadSource = 'RFP');
        Lead two = new Lead(LastName = 'Two', Company = 'Zq Two Co',
            Email = 'two@zq-two.example.com', LeadSource = 'RFP');
        insert new List<Lead>{ one, two };
        RFP_Request__c forOne = new RFP_Request__c(Lead__c = one.Id);
        insert new List<RFP_Request__c>{ forOne, new RFP_Request__c(Lead__c = two.Id),
            new RFP_Request__c(Lead__c = two.Id) };
        List<Product_Enquiry__c> pes = new List<Product_Enquiry__c>{
            new Product_Enquiry__c(Lead__c = one.Id, Product_Name_Raw__c = 'Zq1'),
            new Product_Enquiry__c(Lead__c = two.Id, Product_Name_Raw__c = 'Zq2'),
            new Product_Enquiry__c(Opportunity__c = c.opp.Id, Product_Name_Raw__c = 'Zq3') };
        insert pes;
        update new Product_Enquiry__c(Id = pes[0].Id, RFP_Request__c = null);

        Map<Id, Product_Enquiry__c> saved = new Map<Id, Product_Enquiry__c>([
            SELECT RFP_Request__c FROM Product_Enquiry__c WHERE Id IN :pes]);
        System.assertEquals(forOne.Id, saved.get(pes[0].Id).RFP_Request__c);
        System.assertEquals(null, saved.get(pes[1].Id).RFP_Request__c, 'Two possible requests.');
        System.assertEquals(c.request.Id, saved.get(pes[2].Id).RFP_Request__c);
    }

    // ---------- Opportunity Products ----------

    @IsTest
    static void resolvedProductIsAddedNotifiedAndAcknowledged() {
        Customer c = insertCustomer();
        Product2 product = insertProduct('Zqresolvium 5 mg');
        PricebookEntry price = insertPrice(product.Id, 50, true);
        insert new OpportunityLineItem(OpportunityId = c.opp.Id, PricebookEntryId = price.Id,
            Quantity = 99, UnitPrice = 50);
        Product_Enquiry__c pe = enquiry(c, null, 4);
        pe.Unit__c = 'KG';
        insert pe;

        update new Product_Enquiry__c(Id = pe.Id, Product__c = product.Id,
            Match_Status__c = 'Matched', Unmatched_Status__c = 'Resolved');

        System.assertNotEquals(null, enquiries(c.request.Id)[0].Opportunity_Line_Item_Id__c);
        System.assertEquals(2, lines(c.opp.Id).size());
        System.assertEquals(1, RFP_OpportunityProductHandler.sentNotificationBodies.size());
        System.assert(RFP_NotificationRecipients.resolved.get(c.opp.Id)
            .contains(UserInfo.getUserId()), 'The Opportunity owner is notified.');
        System.assertEquals(1, [SELECT COUNT() FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :'ACK-' + c.message.Id AND Status__c = 'Success']);
    }

    @IsTest
    static void existingPricesAreUsedAndProblemsReported() {
        Customer c = insertCustomer();
        Product2 active = insertProduct('Zqactivium');
        Product2 inactive = insertProduct('Zqinactivium');
        insertPrice(active.Id, 50, true);
        PricebookEntry off = insertPrice(inactive.Id, 20, false);
        Product_Enquiry__c unmatched = enquiry(c, null, 3);
        unmatched.Unit__c = 'KG';
        unmatched.Product_Name_Raw__c = null;
        List<Product_Enquiry__c> pes = new List<Product_Enquiry__c>{
            enquiry(c, active.Id, 1), enquiry(c, inactive.Id, 2),
            enquiry(c, active.Id, null), unmatched };
        insert pes;

        addProducts(pes);

        List<OpportunityLineItem> added = lines(c.opp.Id);
        System.assertEquals(2, added.size());
        System.assertEquals(20, added[0].UnitPrice);
        System.assertEquals(50, added[1].UnitPrice);
        System.assertEquals(true,
            [SELECT IsActive FROM PricebookEntry WHERE Id = :off.Id].IsActive);
        String body = RFP_OpportunityProductHandler.sentNotificationBodies[0];
        System.assert(body.contains('Matched Products (2)'), body);
        System.assert(body.contains('Unmatched Products (1)'), body);
        System.assert(body.contains('Newly Added Products: 3'), body);
        System.assert(body.contains('quantity is missing'), body);
    }

    @IsTest
    static void customPriceBookGetsTheProduct() {
        Customer c = insertCustomer();
        Pricebook2 custom = new Pricebook2(Name = 'Zq custom', IsActive = true);
        insert custom;
        update new Opportunity(Id = c.opp.Id, Pricebook2Id = custom.Id);
        Product2 product = insertProduct('Zqcustomium');
        List<Product_Enquiry__c> pes =
            new List<Product_Enquiry__c>{ enquiry(c, product.Id, 1) };
        insert pes;

        addProducts(pes);

        System.assertEquals(1, lines(c.opp.Id).size());
        System.assertEquals(2,
            [SELECT COUNT() FROM PricebookEntry WHERE Product2Id = :product.Id]);
    }

    @IsTest
    static void identicalLinesShareOneOpportunityProduct() {
        Customer c = insertCustomer();
        Product2 product = insertProduct('Zqsharium');
        insertPrice(product.Id, 5, true);
        List<Product_Enquiry__c> pes = new List<Product_Enquiry__c>{
            enquiry(c, product.Id, 1), enquiry(c, product.Id, 1) };
        insert pes;

        addProducts(pes);
        addProducts(pes);
        RFP_OpportunityProductHandler.createOpportunityProductsForExisting(
            new Set<Id>{ pes[0].Id });
        RFP_OpportunityProductHandler.createOpportunityProductsForExisting(
            new Set<Id>{ c.opp.Id });

        System.assertEquals(1, lines(c.opp.Id).size());
        System.assertEquals(1, RFP_OpportunityProductHandler.sentNotificationBodies.size(),
            'The bell is not repeated.');
    }

    @IsTest
    static void sameRequestAgainBecomesARepeatOrderLead() {
        Customer c = insertCustomer();
        Product2 product = insertProduct('Zqrepeatium');
        insertPrice(product.Id, 5, true);
        List<Product_Enquiry__c> first =
            new List<Product_Enquiry__c>{ enquiry(c, product.Id, 3) };
        insert first;
        addProducts(first);
        List<Product_Enquiry__c> again =
            new List<Product_Enquiry__c>{ enquiry(c, product.Id, 3) };
        insert again;
        addProducts(again);

        System.assertEquals(1, lines(c.opp.Id).size());
        Lead lead = [SELECT Id, OwnerId FROM Lead WHERE Email = :c.contact.Email];
        System.assertEquals(lead.Id,
            [SELECT Lead__c FROM Product_Enquiry__c WHERE Id = :again[0].Id].Lead__c);
        System.assertEquals(1, RFP_RepeatOrderLeadService.sentBodies.size());
        System.assert(RFP_NotificationRecipients.resolved.get(lead.Id).contains(lead.OwnerId));
    }

    // Before the fix a manual product without a unit stopped the whole email.
    @IsTest
    static void manualProductWithoutUnitDoesNotStopTheRequest() {
        Customer c = insertCustomer();
        Product2 product = insertProduct('Zqmanualium');
        PricebookEntry price = insertPrice(product.Id, 5, true);
        insert new OpportunityLineItem(OpportunityId = c.opp.Id, PricebookEntryId = price.Id,
            Quantity = 3, UnitPrice = 5);
        System.assertEquals(1, OpportunityProductNotifier.sentTitles.size());
        System.assert(OpportunityProductNotifier.sentTitles[0].contains('New Product Added'));

        Product_Enquiry__c otherUnit = enquiry(c, product.Id, 3);
        otherUnit.Unit__c = 'KG';
        List<Product_Enquiry__c> pes =
            new List<Product_Enquiry__c>{ enquiry(c, product.Id, 3), otherUnit };
        insert pes;
        addProducts(pes);

        System.assertEquals(2, lines(c.opp.Id).size(), 'Only the other unit is a new line.');
        System.assertEquals(1, [SELECT COUNT() FROM Lead WHERE Email = :c.contact.Email]);
        System.assertEquals(1, OpportunityProductNotifier.sentTitles.size(),
            'Automated lines do not send a second bell.');
    }

    @IsTest
    static void manyManualProductsSendOneBell() {
        Customer c = insertCustomer();
        PricebookEntry price = insertPrice(insertProduct('Zqmanyium').Id, 5, true);
        List<OpportunityLineItem> items = new List<OpportunityLineItem>();
        for (Integer i = 0; i < 14; i++) {
            items.add(new OpportunityLineItem(OpportunityId = c.opp.Id,
                PricebookEntryId = price.Id, Quantity = i + 1, UnitPrice = 5,
                Unit_of_Measurement__c = 'KG'));
        }
        insert items;

        System.assertEquals(1, OpportunityProductNotifier.sentBodies.size());
        System.assert(OpportunityProductNotifier.sentTitles[0].contains('14 New Products'));
        String body = OpportunityProductNotifier.sentBodies[0];
        System.assert(body.contains('Newly Added Products (14)'), body);
        System.assert(body.contains('\u2022 Zqmanyium \u2013 14 KG'), body);
        System.assert(body.length() <= 750, 'Length: ' + body.length());
    }

    @IsTest
    static void bulkUnmatchedProductsSendOneShortBell() {
        Customer c = insertCustomer();
        List<Product_Enquiry__c> pes = new List<Product_Enquiry__c>();
        for (Integer i = 0; i < 60; i++) {
            Product_Enquiry__c pe = enquiry(c, null, i + 1);
            pe.Product_Name_Raw__c = 'Zq unknown product with a long name number ' + i;
            pes.add(pe);
        }
        insert pes;
        addProducts(pes);

        System.assertEquals(1, RFP_OpportunityProductHandler.sentNotificationBodies.size());
        String body = RFP_OpportunityProductHandler.sentNotificationBodies[0];
        System.assert(body.length() <= 750);
        System.assert(body.contains('more'), body);
        System.assertEquals(60, [SELECT COUNT() FROM Task WHERE WhatId IN :pes],
            'One review Task each.');
    }

    // ---------- repeat order Lead ----------

    private static RFP_RepeatOrderLeadService.RepeatItem repeatItem(Integer i) {
        RFP_RepeatOrderLeadService.RepeatItem item = new RFP_RepeatOrderLeadService.RepeatItem();
        item.rawName = 'Zq repeat ' + i;
        item.quantity = i;
        return item;
    }

    @IsTest
    static void repeatOrderLeadNameAndCompanyFallbacks() {
        Opportunity opp = new Opportunity(Name = 'Zq no account', StageName = 'Prospecting',
            CloseDate = Date.today().addDays(5));
        insert opp;
        Lead source = new Lead(FirstName = 'Src', LastName = 'Lead', Company = 'Zq Source Co',
            Email = 'src@zq-src.example.com', LeadSource = 'RFP');
        insert source;
        List<RFP_Request__c> r = new List<RFP_Request__c>{
            new RFP_Request__c(Requester_Name__c = 'Anna Maria Lopez',
                Requester_Phone__c = '12345678', Company_Name__c = 'Zq Repeat Co',
                Requester_Email__c = 'anna@zq-rep.example.com', Opportunity__c = opp.Id),
            new RFP_Request__c(Requester_Name__c = 'Cher'),
            new RFP_Request__c(Lead__c = source.Id),
            new RFP_Request__c(Requester_First_Name__c = 'Solo') };
        insert r;
        List<RFP_RepeatOrderLeadService.RepeatItem> many =
            new List<RFP_RepeatOrderLeadService.RepeatItem>();
        for (Integer i = 1; i <= 12; i++) {
            many.add(repeatItem(i));
        }
        List<RFP_RepeatOrderLeadService.RepeatItem> one =
            new List<RFP_RepeatOrderLeadService.RepeatItem>{ repeatItem(1) };

        Id anna = RFP_RepeatOrderLeadService.createRepeatOrderLead(r[0].Id, null, many);
        Id cher = RFP_RepeatOrderLeadService.createRepeatOrderLead(r[1].Id, opp.Id, one);
        Id fromLead = RFP_RepeatOrderLeadService.createRepeatOrderLead(r[2].Id, opp.Id, one);
        Id solo = RFP_RepeatOrderLeadService.createRepeatOrderLead(r[3].Id, opp.Id, one);

        Map<Id, Lead> leads = new Map<Id, Lead>([
            SELECT FirstName, LastName, Company, Email FROM Lead
            WHERE Id IN :new List<Id>{ anna, cher, fromLead, solo }]);
        System.assertEquals('Anna', leads.get(anna).FirstName);
        System.assertEquals('Maria Lopez', leads.get(anna).LastName);
        System.assertEquals('Zq Repeat Co', leads.get(anna).Company);
        System.assertEquals('Cher', leads.get(cher).Company);
        System.assertEquals('Zq Source Co', leads.get(fromLead).Company);
        System.assertEquals('Solo', leads.get(solo).LastName);
        String bell = RFP_RepeatOrderLeadService.sentBodies[0];
        System.assert(bell.contains('Products Requested (12)'), bell);
        System.assert(bell.contains('\u2022 Zq repeat 12 \u2013 12'), bell);
        System.assert(bell.length() <= 750, 'Length: ' + bell.length());
    }

    @IsTest
    static void repeatOrderFailureIsLoggedAndRolledBack() {
        Customer c = insertCustomer();
        List<RFP_RepeatOrderLeadService.RepeatItem> one =
            new List<RFP_RepeatOrderLeadService.RepeatItem>{ repeatItem(1) };
        RFP_Request__c noOpp = insertRequest();
        delete c.opp;

        System.assertEquals(null,
            RFP_RepeatOrderLeadService.createRepeatOrderLead(null, null, one));
        System.assertEquals(null,
            RFP_RepeatOrderLeadService.createRepeatOrderLead(noOpp.Id, null, one));
        System.assertEquals(null,
            RFP_RepeatOrderLeadService.createRepeatOrderLead(noOpp.Id, c.opp.Id, one));

        System.assertEquals(1, [SELECT COUNT() FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :'ERR-' + noOpp.Id AND Status__c = 'Failed']);
    }

    // ---------- conversion for an existing customer ----------

    @IsTest
    static void convertedRequestMovesToTheExistingCustomer() {
        Customer c = insertCustomer();
        Lead lead = new Lead(LastName = 'Attach', Company = 'Zq Attach Different Co',
            Email = c.contact.Email, LeadSource = 'RFP');
        Database.DMLOptions options = new Database.DMLOptions();
        options.DuplicateRuleHeader.allowSave = true;
        Database.insert(lead, options);
        RFP_Request__c r = new RFP_Request__c(Lead__c = lead.Id);
        insert r;
        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(lead.Id);
        lc.setConvertedStatus(
            [SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);

        Test.startTest();
        Database.LeadConvertResult converted = Database.convertLead(lc, options);
        System.assertEquals(true, converted.isSuccess(), String.valueOf(converted.getErrors()));
        Test.stopTest();

        r = [SELECT Account__c, Contact__c, Opportunity__c FROM RFP_Request__c WHERE Id = :r.Id];
        System.assertEquals(c.account.Id, r.Account__c);
        System.assertEquals(c.contact.Id, r.Contact__c);
        System.assertEquals(converted.getOpportunityId(), r.Opportunity__c);
    }

    // ---------- styled unmatched email (not called by any active flow) ----------

    @IsTest
    static void unmatchedNotifierSendsOneEmailPerOwner() {
        Lead lead = new Lead(LastName = 'Notify', Company = 'Zq Notify Co',
            Email = 'notify@zq-not.example.com', LeadSource = 'RFP');
        insert lead;
        List<Product_Enquiry__c> pes = new List<Product_Enquiry__c>();
        for (Integer i = 0; i < 15; i++) {
            pes.add(new Product_Enquiry__c(Lead__c = lead.Id, Match_Status__c = 'Unmatched',
                Product_Name_Raw__c = 'Zq unknown product with quite a long name ' + i,
                Quantity__c = i == 0 ? null : i));
        }
        insert pes;
        List<Id> ids = new List<Id>(new Map<Id, Product_Enquiry__c>(pes).keySet());

        Integer before = Limits.getEmailInvocations();
        RFP_UnmatchedProductNotifier.sendNotifications(ids);
        System.assertEquals(1, Limits.getEmailInvocations() - before);
        RFP_UnmatchedProductNotifier.notifyOwners(new List<Id>{ ids[0] });
        System.assertEquals(2, Limits.getEmailInvocations() - before);
        RFP_UnmatchedProductNotifier.notifyOwners(new List<Id>());
        System.assertEquals(2, Limits.getEmailInvocations() - before);
        System.assert(RFP_NotificationRecipients.resolved.get(ids[0])
            .contains(UserInfo.getUserId()), 'The bell goes to the current Lead owner.');
    }
}