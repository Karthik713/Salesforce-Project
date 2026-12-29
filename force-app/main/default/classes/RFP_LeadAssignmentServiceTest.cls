/**
 * Round Robin ownership of new RFP Leads. Uses its own temporary users and
 * configuration; "first", "second" and "third" stand for the sequence numbers.
 * Two transactions competing for the tracker cannot be simulated in Apex tests.
 */
@IsTest
private class RFP_LeadAssignmentServiceTest {

    private static Integer counter = 0;
    private static Id first;
    private static Id second;
    private static Id third = UserInfo.getUserId();

    // ---------- helpers ----------

    private static User newUser(String key, Boolean active) {
        return new User(
            LastName = 'Zq ' + key, Alias = 'zq' + key.left(5),
            Email = key + '@zq-user.example.com',
            Username = key + UserInfo.getOrganizationId() + '@zq-user.example.com',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User'].Id,
            TimeZoneSidKey = 'Asia/Kolkata', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US',
            IsActive = active
        );
    }

    private static void insertUsers(Boolean secondIsActive) {
        List<User> users = new List<User>{
            newUser('rrone', true), newUser('rrtwo', secondIsActive) };
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert users;
        }
        first = users[0].Id;
        second = users[1].Id;
    }

    private static RFP_Assignment_Member__c member(Id userId, Integer sequence) {
        return new RFP_Assignment_Member__c(User__c = userId, Sequence_Number__c = sequence,
            Active__c = true, Available__c = true);
    }

    // The production configuration: three members, the third is the fallback.
    private static List<RFP_Assignment_Member__c> configure(Boolean secondIsActive) {
        insertUsers(secondIsActive);
        List<RFP_Assignment_Member__c> members = new List<RFP_Assignment_Member__c>{
            member(first, 1), member(second, 2), member(third, 3) };
        members[2].Is_Fallback__c = true;
        insert members;
        insert new RFP_Assignment_Tracker__c(Name = 'RFP Lead Assignment',
            Assignment_Key__c = RFP_LeadAssignmentService.TRACKER_KEY,
            Last_Assigned_Sequence__c = 0);
        return members;
    }

    private static List<Lead> newLeads(Integer count) {
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < count; i++) {
            counter++;
            leads.add(new Lead(LastName = 'Turn' + counter, Company = 'Zq Turn Co ' + counter,
                Email = 'turn' + counter + '@zq-turn.example.com', LeadSource = 'RFP',
                OwnerId = UserInfo.getUserId()));
        }
        return leads;
    }

    // Saved owners, in creation order.
    private static List<Id> assign(Integer count) {
        List<Lead> leads = newLeads(count);
        RFP_LeadAssignmentService.insertLeads(leads);
        return ownersOf(leads);
    }

    private static List<Id> ownersOf(List<Lead> leads) {
        Map<Id, Lead> saved = new Map<Id, Lead>([SELECT OwnerId FROM Lead WHERE Id IN :leads]);
        List<Id> owners = new List<Id>();
        for (Lead l : leads) {
            owners.add(saved.get(l.Id).OwnerId);
        }
        return owners;
    }

    private static List<RFP_Request__c> insertRequests(Integer count) {
        List<RFP_Request__c> requests = new List<RFP_Request__c>();
        for (Integer i = 0; i < count; i++) {
            counter++;
            requests.add(new RFP_Request__c(Requester_Last_Name__c = 'Buyer' + counter,
                Company_Name__c = 'Zq Buyer Co ' + counter,
                Requester_Email__c = 'buyer' + counter + '@zq-rr.example.com'));
        }
        insert requests;
        return requests;
    }

    private static void match(List<RFP_Request__c> requests) {
        List<RFP_CustomerMatchingService.MatchingInput> inputs =
            new List<RFP_CustomerMatchingService.MatchingInput>();
        for (RFP_Request__c r : requests) {
            RFP_CustomerMatchingService.MatchingInput i =
                new RFP_CustomerMatchingService.MatchingInput();
            i.rfpRequestId = r.Id;
            inputs.add(i);
        }
        for (RFP_CustomerMatchingService.MatchingOutput out :
                RFP_CustomerMatchingService.matchCustomers(inputs)) {
            System.assertEquals(true, out.success, 'Matching: ' + out.message);
        }
    }

    private static Lead leadOf(RFP_Request__c request) {
        Id leadId = [SELECT Lead__c FROM RFP_Request__c WHERE Id = :request.Id].Lead__c;
        return [SELECT Id, OwnerId, Owner.Name FROM Lead WHERE Id = :leadId];
    }

    private static RFP_Assignment_Tracker__c tracker() {
        return [SELECT Last_Assigned_Sequence__c, Last_Assigned_User__c, Last_Assigned_At__c
                FROM RFP_Assignment_Tracker__c
                WHERE Assignment_Key__c = :RFP_LeadAssignmentService.TRACKER_KEY];
    }

    // The same access as the real Lead owners.
    private static void giveOwnerAccess() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<PermissionSetAssignment> access = new List<PermissionSetAssignment>();
            for (PermissionSet p : [SELECT Id FROM PermissionSet
                    WHERE Name IN ('RFP_Lead_Owner', 'RFP_Notification_Viewer')]) {
                access.add(new PermissionSetAssignment(
                    AssigneeId = first, PermissionSetId = p.Id));
            }
            insert access;
        }
    }

    private static Database.LeadConvertResult convert(Id leadId) {
        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(leadId);
        lc.setConvertedStatus(
            [SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);
        return Database.convertLead(lc, false);
    }

    private static Decimal total(Id userId) {
        return [SELECT Total_Assigned_Leads__c FROM RFP_Assignment_Member__c
                WHERE User__c = :userId].Total_Assigned_Leads__c;
    }

    // ---------- rotation ----------

    @IsTest
    static void firstFourEmailsFollowTheSequence() {
        configure(true);
        List<RFP_Request__c> requests = insertRequests(4);
        List<Id> expected = new List<Id>{ first, second, third, first };

        Test.startTest();
        for (Integer i = 0; i < 4; i++) {
            match(new List<RFP_Request__c>{ requests[i] });
        }
        Test.stopTest();

        for (Integer i = 0; i < 4; i++) {
            System.assertEquals(expected[i], leadOf(requests[i]).OwnerId, 'Lead ' + (i + 1));
        }
        System.assertEquals(1, tracker().Last_Assigned_Sequence__c);
        System.assertEquals(first, tracker().Last_Assigned_User__c);
        System.assertNotEquals(null, tracker().Last_Assigned_At__c);
        System.assertEquals(2, total(first));
        System.assertEquals(1, total(second));
        System.assertEquals(1, total(third));
    }

    @IsTest
    static void thirtyLeadsInSeparateRunsAreSharedEqually() {
        configure(true);
        List<Id> cycle = new List<Id>{ first, second, third };

        Test.startTest();
        // Runs of 2 and 4, so a run rarely starts at the first member.
        List<Id> owners = new List<Id>();
        for (Integer i = 0; i < 5; i++) {
            owners.addAll(assign(2));
            owners.addAll(assign(4));
        }
        Test.stopTest();

        System.assertEquals(30, owners.size());
        for (Integer i = 0; i < 30; i++) {
            System.assertEquals(cycle[Math.mod(i, 3)], owners[i], 'Lead ' + (i + 1));
        }
        for (Id userId : cycle) {
            System.assertEquals(10, total(userId));
        }
        System.assertEquals(3, tracker().Last_Assigned_Sequence__c);
    }

    @IsTest
    static void bulkMatchingUsesTheRotation() {
        configure(true);
        List<RFP_Request__c> requests = insertRequests(30);

        Test.startTest();
        match(requests);
        Test.stopTest();

        for (AggregateResult row : [SELECT OwnerId o, COUNT(Id) c FROM Lead
                WHERE Email LIKE 'buyer%@zq-rr.example.com' GROUP BY OwnerId]) {
            System.assertEquals(10, row.get('c'));
        }
        System.assertEquals(30,
            [SELECT COUNT() FROM Lead WHERE Email LIKE 'buyer%@zq-rr.example.com']);
        System.assertEquals(30, RFP_CustomerMatchingService.consolidatedTitles.size());
    }

    @IsTest
    static void assignmentCostDoesNotGrowWithTheNumberOfLeads() {
        configure(true);
        List<Lead> one = newLeads(1);
        List<Lead> many = newLeads(200);

        Test.startTest();
        Integer q0 = Limits.getQueries();
        RFP_LeadAssignmentService.insertLeads(one);
        Integer q1 = Limits.getQueries();
        RFP_LeadAssignmentService.insertLeads(many);
        Integer q2 = Limits.getQueries();
        Test.stopTest();

        System.assertEquals(q1 - q0, q2 - q1, 'Same number of queries for 1 and 200 Leads.');
        System.assertEquals(201, total(first) + total(second) + total(third));
    }

    // ---------- eligibility ----------

    @IsTest
    static void inactiveUserIsSkipped() {
        configure(false);
        System.assertEquals(new List<Id>{ first, third, first, third }, assign(4));
    }

    @IsTest
    static void unavailableAndRemovedMembersAreSkippedUntilTheyReturn() {
        List<RFP_Assignment_Member__c> members = configure(true);
        members[1].Available__c = false;
        update members[1];
        System.assertEquals(new List<Id>{ first, third, first }, assign(3));

        members[1].Available__c = true;
        members[2].Active__c = false;
        update new List<RFP_Assignment_Member__c>{ members[1], members[2] };
        System.assertEquals(new List<Id>{ second, first, second }, assign(3));
    }

    @IsTest
    static void onlyEligibleMemberGetsEveryLead() {
        List<RFP_Assignment_Member__c> members = configure(true);
        members[0].Available__c = false;
        members[2].Active__c = false;
        update members;
        System.assertEquals(new List<Id>{ second, second, second }, assign(3));
        System.assertEquals(3, total(second));
    }

    @IsTest
    static void fallbackIsUsedWithoutMovingTheRotation() {
        List<RFP_Assignment_Member__c> members = configure(true);
        assign(1);
        for (RFP_Assignment_Member__c m : members) {
            m.Available__c = false;
        }
        update members;

        System.assertEquals(new List<Id>{ third, third }, assign(2));
        System.assertEquals(1, tracker().Last_Assigned_Sequence__c);
        System.assertEquals(third, tracker().Last_Assigned_User__c);
        System.assertEquals(2, total(third));

        members[1].Available__c = true;
        update members[1];
        System.assertEquals(new List<Id>{ second }, assign(1));
    }

    @IsTest
    static void withoutFallbackTheRequestOwnerIsKeptAndLogged() {
        List<RFP_Assignment_Member__c> members = configure(false);
        delete new List<RFP_Assignment_Member__c>{ members[0], members[2] };

        List<Lead> leads = newLeads(2);
        RFP_LeadAssignmentService.insertLeads(leads);

        System.assertEquals(
            new List<Id>{ UserInfo.getUserId(), UserInfo.getUserId() }, ownersOf(leads));
        System.assertEquals(0, tracker().Last_Assigned_Sequence__c);
        RFP_Processing_Event__c log = [SELECT Message__c, Stage__c FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :'ERR-' + leads[0].Id AND Status__c = 'Failed'];
        System.assertEquals('Lead Creation', log.Stage__c);
        System.assert(log.Message__c.contains('no eligible member'));
    }

    // ---------- the rotation must not move ----------

    @IsTest
    static void existingLeadAndRepliesKeepTheirOwner() {
        configure(true);
        List<RFP_Request__c> requests = insertRequests(2);
        Lead existing = new Lead(LastName = 'Known', Company = 'Zq Known Co', LeadSource = 'RFP',
            Email = 'known@zq-rr.example.com', OwnerId = second);
        insert existing;
        requests[0].Requester_Email__c = existing.Email;
        update requests[0];

        // The first two are an existing Lead, the third a new customer, the last a reply.
        match(new List<RFP_Request__c>{ requests[0] });
        match(new List<RFP_Request__c>{ requests[0] });
        System.assertEquals(0, tracker().Last_Assigned_Sequence__c);
        match(new List<RFP_Request__c>{ requests[1] });
        match(new List<RFP_Request__c>{ requests[1] });

        System.assertEquals(existing.Id, leadOf(requests[0]).Id);
        System.assertEquals(second, leadOf(requests[0]).OwnerId);
        System.assertEquals(first, leadOf(requests[1]).OwnerId);
        System.assertEquals(1, tracker().Last_Assigned_Sequence__c);
        System.assertEquals(1, total(first));
        System.assertEquals(0, total(second));
    }

    @IsTest
    static void existingCustomerGetsNoLeadAndNoTurn() {
        configure(true);
        Account a = new Account(Name = 'Zq Round Robin Customer Ltd');
        insert a;
        insert new Contact(LastName = 'Existing', Email = 'contact@zq-rr.example.com',
            AccountId = a.Id);
        RFP_Request__c request = insertRequests(1)[0];
        request.Requester_Email__c = 'contact@zq-rr.example.com';
        update request;

        match(new List<RFP_Request__c>{ request });

        request = [SELECT Lead__c, Opportunity__r.OwnerId FROM RFP_Request__c
                   WHERE Id = :request.Id];
        System.assertEquals(null, request.Lead__c);
        System.assertEquals(UserInfo.getUserId(), request.Opportunity__r.OwnerId);
        System.assertEquals(0, tracker().Last_Assigned_Sequence__c);
    }

    @IsTest
    static void duplicateEmailIsCapturedOnce() {
        configure(true);
        Messaging.InboundEmail email = new Messaging.InboundEmail();
        email.fromAddress = 'twice@zq-rr.example.com';
        email.subject = 'RFQ twice';
        email.plainTextBody = 'Please quote.';
        email.messageId = '<zq-rr-twice@example.com>';
        for (Integer i = 0; i < 2; i++) {
            System.assertEquals(true, new RFP_EmailServiceHandler()
                .handleInboundEmail(email, new Messaging.InboundEnvelope()).success);
        }
        System.assertEquals(1, [SELECT COUNT() FROM RFP_Email_Message__c
            WHERE Message_Id__c = '<zq-rr-twice@example.com>']);
        System.assertEquals(0, tracker().Last_Assigned_Sequence__c);
    }

    @IsTest
    static void failedLeadDoesNotUseATurnAndTheRetryContinues() {
        configure(true);
        assign(1);
        List<Lead> leads = newLeads(3);
        leads[1].LastName = null;

        Boolean failed = false;
        try {
            RFP_LeadAssignmentService.insertLeads(leads);
        } catch (DmlException e) {
            failed = true;
        }

        System.assert(failed, 'The caller must see the failure, so the email is retried.');
        System.assertEquals(0, [SELECT COUNT() FROM Lead WHERE Email = :leads[0].Email],
            'All or none, as before.');
        System.assertEquals(1, tracker().Last_Assigned_Sequence__c);
        System.assertEquals(0, total(second));
        System.assertEquals(new List<Id>{ second }, assign(1));
    }

    @IsTest
    static void manualLeadIsNotAssigned() {
        configure(true);
        List<Lead> leads = newLeads(1);
        insert leads;
        System.assertEquals(new List<Id>{ UserInfo.getUserId() }, ownersOf(leads));
        System.assertEquals(0, tracker().Last_Assigned_Sequence__c);
    }

    @IsTest
    static void missingTrackerIsCreatedOnceAndGapsAreAllowed() {
        List<RFP_Assignment_Member__c> members = configure(true);
        delete tracker();
        members[2].Sequence_Number__c = 50;
        update members[2];

        System.assertEquals(new List<Id>{ first, second, third }, assign(3));
        System.assertEquals(50, tracker().Last_Assigned_Sequence__c);

        // The last position no longer exists: start again with the lowest.
        delete members[2];
        System.assertEquals(new List<Id>{ first }, assign(1));
        System.assertEquals(1, [SELECT COUNT() FROM RFP_Assignment_Tracker__c]);

        RFP_LeadAssignmentService.insertLeads(new List<Lead>());
        System.assertEquals(1, tracker().Last_Assigned_Sequence__c);
    }

    // ---------- Tasks, bells and access ----------

    @IsTest
    static void ownerGetsTheReviewTaskAndBothBells() {
        configure(true);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<Group> groups = [SELECT Id FROM Group WHERE Type = 'Regular'
                AND DeveloperName = :RFP_NotificationRecipients.GROUP_NAME];
            if (groups.isEmpty()) {
                groups.add(new Group(Name = 'RFP Notification Users',
                    DeveloperName = RFP_NotificationRecipients.GROUP_NAME));
                insert groups;
            }
            insert new GroupMember(GroupId = groups[0].Id, UserOrGroupId = second);
        }
        Product2 product = new Product2(Name = 'Zqroundrobinium', IsActive = true);
        insert product;
        RFP_Request__c request = insertRequests(1)[0];
        Product_Enquiry__c matched = new Product_Enquiry__c(RFP_Request__c = request.Id,
            Product_Name_Raw__c = product.Name, Product__c = product.Id,
            Match_Status__c = 'Matched', Quantity__c = 1);
        Product_Enquiry__c unmatched = new Product_Enquiry__c(RFP_Request__c = request.Id,
            Product_Name_Raw__c = 'Zqunknownium', Match_Status__c = 'Unmatched', Quantity__c = 1);
        insert new List<Product_Enquiry__c>{ matched, unmatched };

        Test.startTest();
        match(new List<RFP_Request__c>{ request });
        Test.stopTest();

        Lead lead = leadOf(request);
        System.assertEquals(first, lead.OwnerId);
        System.assertEquals(2,
            [SELECT COUNT() FROM Product_Enquiry__c WHERE Lead__c = :lead.Id]);

        List<Task> tasks = [SELECT OwnerId, WhatId FROM Task
            WHERE WhatId IN (SELECT Id FROM Product_Enquiry__c WHERE Lead__c = :lead.Id)];
        System.assertEquals(1, tasks.size(), 'One Task, for the unmatched product only.');
        System.assertEquals(unmatched.Id, tasks[0].WhatId);
        System.assertEquals(first, tasks[0].OwnerId, 'The Task belongs to the Lead owner.');

        Set<String> leadBell = RFP_NotificationRecipients.resolved.get(lead.Id);
        System.assert(leadBell.contains(first), 'The owner is notified.');
        System.assert(!leadBell.contains(second),
            'A group member who is neither owner nor administrator is not notified.');
        System.assert(!RFP_NotificationRecipients.resolved.containsKey(unmatched.Id),
            'No separate bell for the unmatched product.');
        System.assertEquals(1, RFP_CustomerMatchingService.consolidatedTitles.size());
        System.assert(!RFP_CustomerMatchingService.consolidatedBodies[0]
            .contains('Assigned to'), 'The owner name is no longer in the body.');
        System.assertEquals(1, RFP_CustomerMatchingService.leadAckSubjects.size(),
            'The customer still gets one acknowledgement.');
    }

    // The email job runs as the Automated Process user.
    @IsTest
    static void automatedProcessCanAssign() {
        configure(true);
        RFP_Request__c request = insertRequests(1)[0];
        User automatedProcess = [SELECT Id FROM User WHERE Alias = 'autoproc' LIMIT 1];
        System.runAs(automatedProcess) {
            match(new List<RFP_Request__c>{ request });
        }
        System.assertEquals(first, leadOf(request).OwnerId);
        System.assertEquals(1, tracker().Last_Assigned_Sequence__c);
    }

    @IsTest
    static void standardUserCanConvertTheAssignedLead() {
        configure(true);
        giveOwnerAccess();
        Product2 product = new Product2(Name = 'Zqconvertium', IsActive = true);
        insert product;
        RFP_Request__c request = insertRequests(1)[0];
        insert new Product_Enquiry__c(RFP_Request__c = request.Id, Product__c = product.Id,
            Product_Name_Raw__c = product.Name, Match_Status__c = 'Matched', Quantity__c = 3);
        match(new List<RFP_Request__c>{ request });
        Lead lead = leadOf(request);

        Database.LeadConvertResult converted;
        Test.startTest();
        System.runAs(new User(Id = first)) {
            converted = convert(lead.Id);
        }
        Test.stopTest();

        System.assertEquals(true, converted.isSuccess(), 'Convert: ' + converted.getErrors());
        System.assertEquals(first, [SELECT OwnerId FROM Opportunity
            WHERE Id = :converted.getOpportunityId()].OwnerId);
        System.assertEquals(1, [SELECT COUNT() FROM OpportunityLineItem
            WHERE OpportunityId = :converted.getOpportunityId()]);
    }

    // The whole path as the Lead owner. The classes behind it need API version 66
    // or lower: from 67 on, Apex runs with the user's own permissions by default.
    @IsTest
    static void leadOwnerReviewsConvertsAndTheCustomerIsInformed() {
        configure(true);
        giveOwnerAccess();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            // Already a member in the org: ignored.
            Database.insert(new GroupMember(UserOrGroupId = third, GroupId = [
                SELECT Id FROM Group WHERE Type = 'Regular'
                AND DeveloperName = :RFP_NotificationRecipients.GROUP_NAME].Id), false);
        }
        Product2 product = new Product2(Name = 'Zqreviewium', IsActive = true);
        insert product;
        RFP_Email_Thread__c thread = new RFP_Email_Thread__c(Thread_Key__c = 'ZQRR:1',
            Normalized_Subject__c = 'zq rr', Requester_Email__c = 'review@zq-rr.example.com',
            First_Message_At__c = System.now(), Last_Message_At__c = System.now());
        insert thread;
        RFP_Email_Message__c message = new RFP_Email_Message__c(Email_Thread__c = thread.Id,
            Message_Id__c = '<zq-rr-review@example.com>', Direction__c = 'Inbound',
            From_Address__c = 'review@zq-rr.example.com', Subject__c = 'RFQ',
            Body_Text__c = 'x', Processing_Status__c = 'Processed');
        insert message;
        RFP_Request__c request = insertRequests(1)[0];
        List<Product_Enquiry__c> pes = new List<Product_Enquiry__c>();
        for (String name : new List<String>{ 'Zqreviewium typo', 'Zqnotsoldium' }) {
            pes.add(new Product_Enquiry__c(RFP_Request__c = request.Id,
                Product_Name_Raw__c = name, Match_Status__c = 'Unmatched', Quantity__c = 2,
                Source_Message__c = message.Id));
        }
        insert pes;
        match(new List<RFP_Request__c>{ request });
        Lead lead = leadOf(request);
        System.assertEquals(first, lead.OwnerId);

        Database.LeadConvertResult converted;
        Test.startTest();
        System.runAs(new User(Id = first)) {
            // As in the user interface, with the owner's own field access.
            update as user new Product_Enquiry__c(Id = pes[0].Id,
                Product__c = product.Id, Unmatched_Status__c = 'Resolved');
            update as user new Product_Enquiry__c(Id = pes[1].Id,
                Unmatched_Status__c = 'Rejected');
            converted = convert(lead.Id);
        }
        Test.stopTest();

        System.assertEquals(true, converted.isSuccess(), 'Convert: ' + converted.getErrors());
        Id oppId = converted.getOpportunityId();
        request = [SELECT Opportunity__c, Contact__c FROM RFP_Request__c WHERE Id = :request.Id];
        System.assertEquals(oppId, request.Opportunity__c);
        System.assertEquals(converted.getContactId(), request.Contact__c);
        System.assertEquals(product.Id, [SELECT Product2Id FROM OpportunityLineItem
            WHERE OpportunityId = :oppId].Product2Id, 'Only the resolved product is added.');
        System.assertNotEquals(null, [SELECT Opportunity_Line_Item_Id__c FROM Product_Enquiry__c
            WHERE Id = :pes[0].Id].Opportunity_Line_Item_Id__c);
        System.assertEquals(1, [SELECT COUNT() FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c = :'ACK-' + message.Id AND Status__c = 'Success'],
            'The customer gets the outcome email.');
        Set<String> bell = RFP_NotificationRecipients.resolved.get(oppId);
        System.assert(bell.contains(first), 'The owner is notified.');
        System.assertEquals([SELECT Profile.PermissionsModifyAllData FROM User
            WHERE Id = :third].Profile.PermissionsModifyAllData, bell.contains(third),
            'Of the group, only an administrator is notified as well.');
    }

    // The review must still block a conversion while a product is open.
    @IsTest
    static void leadOwnerCannotConvertBeforeTheReview() {
        configure(true);
        giveOwnerAccess();
        RFP_Request__c request = insertRequests(1)[0];
        insert new Product_Enquiry__c(RFP_Request__c = request.Id,
            Product_Name_Raw__c = 'Zqopenium', Match_Status__c = 'Unmatched', Quantity__c = 1);
        match(new List<RFP_Request__c>{ request });
        Id leadId = leadOf(request).Id;
        Database.LeadConvertResult converted;
        System.runAs(new User(Id = first)) {
            converted = convert(leadId);
        }
        System.assertEquals(false, converted.isSuccess());
        System.assert(converted.getErrors()[0].getMessage().contains('Lead conversion blocked'));
    }

    @IsTest
    static void leadOwnerPermissionSetAllowsTheProductReview() {
        insertUsers(true);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new PermissionSetAssignment(AssigneeId = first, PermissionSetId =
                [SELECT Id FROM PermissionSet WHERE Name = 'RFP_Lead_Owner'].Id);
        }
        System.runAs(new User(Id = first)) {
            System.assert(Schema.sObjectType.Product_Enquiry__c.isUpdateable());
            System.assert(Schema.sObjectType.Product_Enquiry__c.fields
                .Unmatched_Status__c.isUpdateable());
            System.assert(Schema.sObjectType.Product_Enquiry__c.fields.Product__c.isUpdateable());
            System.assert(!Schema.sObjectType.Product_Enquiry__c.isDeletable());
        }
    }

    // ---------- configuration rules ----------

    private static void assertRejected(RFP_Assignment_Member__c m, String reason) {
        System.assertEquals(false, Database.insert(m, false).isSuccess(), reason);
    }

    @IsTest
    static void ambiguousConfigurationIsRejected() {
        insertUsers(true);
        RFP_Assignment_Member__c valid = member(first, 1);
        valid.Is_Fallback__c = true;
        insert valid;

        assertRejected(member(first, 2), 'The same user twice.');
        assertRejected(member(second, 1), 'The same sequence number twice.');
        assertRejected(member(second, 0), 'Sequence numbers start at 1.');
        assertRejected(member(null, 2), 'A member needs a user.');
        RFP_Assignment_Member__c secondFallback = member(second, 2);
        secondFallback.Is_Fallback__c = true;
        assertRejected(secondFallback, 'Two fallback members.');

        System.assertEquals(true, Database.insert(member(second, 2), false).isSuccess());
        valid.Is_Fallback__c = false;
        update valid;
        System.assertEquals(null, [SELECT Fallback_Key__c FROM RFP_Assignment_Member__c
            WHERE Id = :valid.Id].Fallback_Key__c);
    }
}