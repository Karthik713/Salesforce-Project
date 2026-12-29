/**
 * Tests who receives the RFP bells: the current record owner plus the
 * administrators in the Public Group RFP_Notification_Users, each once.
 * Uses its own temporary users and its own group members only.
 */
@IsTest
private class RFP_NotificationRecipientsTest {

    // As in production: two Standard Users and one administrator in the group.
    private static User ramya;
    private static User kalyan;
    private static User admin;
    private static User nestedAdmin;
    private static User inactiveAdmin;

    private static User newUser(String key, Id profileId, Boolean active) {
        return new User(
            LastName = 'Zq ' + key, Alias = 'zq' + key.left(5),
            Email = key + '@zq-user.example.com',
            Username = key + UserInfo.getOrganizationId() + '@zq-user.example.com',
            ProfileId = profileId,
            TimeZoneSidKey = 'Asia/Kolkata', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US',
            IsActive = active
        );
    }

    private static Id groupId() {
        List<Group> groups = [
            SELECT Id FROM Group
            WHERE DeveloperName = :RFP_NotificationRecipients.GROUP_NAME AND Type = 'Regular'
        ];
        if (groups.isEmpty()) {
            groups.add(new Group(Name = 'RFP Notification Users',
                DeveloperName = RFP_NotificationRecipients.GROUP_NAME));
            insert groups;
        }
        return groups[0].Id;
    }

    // The group holds exactly these users for the test (rolled back afterwards).
    private static void insertMembers() {
        Id standard = [SELECT Id FROM Profile WHERE Name = 'Standard User'].Id;
        Id administrator = [SELECT Id FROM Profile WHERE Name = 'System Administrator'].Id;
        ramya = newUser('ramya', standard, true);
        kalyan = newUser('kalyan', standard, true);
        admin = newUser('admin', administrator, true);
        nestedAdmin = newUser('nested', administrator, true);
        inactiveAdmin = newUser('inactive', administrator, false);

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<User>{ ramya, kalyan, admin, nestedAdmin, inactiveAdmin };
            Id parentId = groupId();
            delete [SELECT Id FROM GroupMember WHERE GroupId = :parentId];
            Group child = new Group(Name = 'Zq Child', DeveloperName = 'Zq_Child_Group');
            insert child;
            insert new List<GroupMember>{
                new GroupMember(GroupId = parentId, UserOrGroupId = ramya.Id),
                new GroupMember(GroupId = parentId, UserOrGroupId = kalyan.Id),
                new GroupMember(GroupId = parentId, UserOrGroupId = admin.Id),
                new GroupMember(GroupId = parentId, UserOrGroupId = inactiveAdmin.Id),
                new GroupMember(GroupId = parentId, UserOrGroupId = child.Id),
                new GroupMember(GroupId = child.Id, UserOrGroupId = nestedAdmin.Id)
            };
        }
    }

    private static List<Lead> insertLeads(Integer count) {
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < count; i++) {
            leads.add(new Lead(LastName = 'Bell' + i, Company = 'Zq Bell Co ' + i,
                Email = 'bell' + i + '@zq-bell.example.com', LeadSource = 'RFP'));
        }
        insert leads;
        return leads;
    }

    private static List<String> recipientsFor(Id recordId, Id ownerId) {
        RFP_NotificationRecipients.Request request = new RFP_NotificationRecipients.Request();
        request.recordId = recordId;
        request.ownerId = ownerId;
        return RFP_NotificationRecipients.getRecipients(
            new List<RFP_NotificationRecipients.Request>{ request })[0].recipientIds;
    }

    private static Set<String> ids(List<User> users) {
        Set<String> result = new Set<String>();
        for (User u : users) {
            result.add(String.valueOf(u.Id));
        }
        return result;
    }

    // Scenario 1: Lead assigned to Ramya.
    @IsTest
    static void leadOfRamyaGoesToRamyaAndTheAdministrators() {
        insertMembers();
        Lead lead = insertLeads(1)[0];

        List<String> result = recipientsFor(lead.Id, ramya.Id);

        System.assertEquals(ids(new List<User>{ ramya, admin, nestedAdmin }),
            new Set<String>(result));
        System.assert(!result.contains(kalyan.Id), 'Not the owner: no notification.');
        System.assert(!result.contains(inactiveAdmin.Id), 'Inactive users are left out.');
        System.assertEquals(3, result.size(), 'One notification each.');
    }

    // Scenario 2: Lead assigned to Ram Kalyan.
    @IsTest
    static void leadOfKalyanGoesToKalyanAndTheAdministrators() {
        insertMembers();
        Lead lead = insertLeads(1)[0];

        List<String> result = recipientsFor(lead.Id, kalyan.Id);

        System.assertEquals(ids(new List<User>{ kalyan, admin, nestedAdmin }),
            new Set<String>(result));
        System.assert(!result.contains(ramya.Id), 'Not the owner: no notification.');
    }

    // Scenario 3: Lead assigned to the administrator: one notification only.
    @IsTest
    static void leadOfTheAdministratorIsNotifiedOnce() {
        insertMembers();
        Lead lead = insertLeads(1)[0];

        List<String> result = recipientsFor(lead.Id, admin.Id);

        System.assertEquals(ids(new List<User>{ admin, nestedAdmin }),
            new Set<String>(result), 'Neither Standard User is notified.');
        System.assertEquals(2, result.size(), 'The owner is not listed twice.');
    }

    // The owner is read each time, so a reassignment moves the bell.
    @IsTest
    static void reassignmentMovesTheNotification() {
        insertMembers();
        Lead lead = insertLeads(1)[0];

        System.assert(recipientsFor(lead.Id, ramya.Id).contains(ramya.Id));
        List<String> afterwards = recipientsFor(lead.Id, kalyan.Id);

        System.assert(afterwards.contains(kalyan.Id), 'The new owner is notified.');
        System.assert(!afterwards.contains(ramya.Id), 'The previous owner is not.');
        System.assert(afterwards.contains(admin.Id));
    }

    // Opportunity-only notification: its owner and the administrators.
    @IsTest
    static void opportunityGoesToItsOwnerAndTheAdministrators() {
        insertMembers();
        Opportunity opp = new Opportunity(Name = 'Zq private', StageName = 'Prospecting',
            CloseDate = Date.today().addDays(5));
        insert opp;

        Set<String> result = RFP_NotificationRecipients.resolve(
            new Map<Id, Id>{ opp.Id => kalyan.Id }).get(opp.Id);

        System.assertEquals(ids(new List<User>{ kalyan, admin, nestedAdmin }), result);
    }

    @IsTest
    static void bulkUsesFewQueries() {
        insertMembers();
        Map<Id, Id> owners = new Map<Id, Id>();
        for (Lead l : insertLeads(205)) {
            owners.put(l.Id, ramya.Id);
        }

        Test.startTest();
        Map<Id, Set<String>> result = RFP_NotificationRecipients.resolve(owners);
        RFP_NotificationRecipients.resolve(owners);
        Integer used = Limits.getQueries();
        Test.stopTest();

        System.assertEquals(205, result.size());
        for (Set<String> userIds : result.values()) {
            System.assertEquals(ids(new List<User>{ ramya, admin, nestedAdmin }), userIds);
        }
        System.assert(used <= 3, 'The group is read once per transaction: ' + used);
    }

    @IsTest
    static void missingOwnerAndNoRecordsAreSafe() {
        System.assertEquals(0,
            RFP_NotificationRecipients.resolve(new Map<Id, Id>()).size());
        Lead lead = insertLeads(1)[0];
        System.assertNotEquals(null, RFP_NotificationRecipients.resolve(
            new Map<Id, Id>{ lead.Id => null }).get(lead.Id));
    }

    // The email automation runs as this user, so the lookups must work for it.
    @IsTest
    static void worksForAutomatedProcess() {
        insertMembers();
        Lead lead = insertLeads(1)[0];
        User automated = [SELECT Id FROM User WHERE Alias = 'autoproc' LIMIT 1];

        System.runAs(automated) {
            Set<String> result = RFP_NotificationRecipients.resolve(
                new Map<Id, Id>{ lead.Id => ramya.Id }).get(lead.Id);
            System.assertEquals(ids(new List<User>{ ramya, admin, nestedAdmin }), result);
        }
    }

    @IsTest
    static void leadBellGoesToOwnerAndAdministratorsOnly() {
        insertMembers();
        RFP_Request__c request = new RFP_Request__c(
            Requester_Last_Name__c = 'Bellman', Company_Name__c = 'Zq Bellman Co',
            Requester_Email__c = 'bellman@zq-bell.example.com');
        insert request;
        RFP_CustomerMatchingService.MatchingInput input =
            new RFP_CustomerMatchingService.MatchingInput();
        input.rfpRequestId = request.Id;

        RFP_CustomerMatchingService.matchCustomers(
            new List<RFP_CustomerMatchingService.MatchingInput>{ input });

        Lead lead = [SELECT Id, OwnerId FROM Lead WHERE Email = 'bellman@zq-bell.example.com'];
        System.assertEquals(UserInfo.getUserId(), lead.OwnerId, 'Ownership is unchanged.');
        Set<String> result = RFP_NotificationRecipients.resolved.get(lead.Id);
        System.assert(result.contains(lead.OwnerId));
        System.assert(result.contains(admin.Id));
        System.assert(!result.contains(ramya.Id) && !result.contains(kalyan.Id),
            'Group members who do not own the Lead are not notified.');
        System.assertEquals(1, RFP_CustomerMatchingService.consolidatedTitles.size());
    }
}