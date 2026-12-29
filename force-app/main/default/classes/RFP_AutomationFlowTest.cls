/**
 * Tests for the flow changes. Deployed together with the flows, because they
 * need the new flow versions to be active.
 */
@IsTest
private class RFP_AutomationFlowTest {

    @IsTest
    static void leadWithoutEmailCanBeSaved() {
        Lead lead = new Lead(LastName = 'NoMail', Company = 'Zq NoMail Co', LeadSource = 'Web');
        Database.SaveResult result = Database.insert(lead, false);
        System.assertEquals(true, result.isSuccess(), String.valueOf(result.getErrors()));
    }

    @IsTest
    static void unmatchedProductOnExistingOpportunityGetsOneTask() {
        Account a = new Account(Name = 'Zq Flow Customer Ltd');
        insert a;
        Opportunity opp = new Opportunity(Name = 'Zq flow', AccountId = a.Id,
            StageName = 'Prospecting', CloseDate = Date.today().addDays(10));
        insert opp;
        Product_Enquiry__c pe = new Product_Enquiry__c(
            Product_Name_Raw__c = 'Zqunknownium', Match_Status__c = 'Unmatched', Quantity__c = 1);
        insert pe;
        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE WhatId = :pe.Id]);

        Test.startTest();
        pe.Opportunity__c = opp.Id;
        update pe;
        pe.Quantity__c = 2;
        update pe;
        Test.stopTest();

        List<Task> tasks = [SELECT OwnerId, Subject FROM Task WHERE WhatId = :pe.Id];
        System.assertEquals(1, tasks.size(), 'Exactly one review Task.');
        System.assertEquals('Review Unmatched Product Enquiry', tasks[0].Subject);
        System.assertEquals(UserInfo.getUserId(), tasks[0].OwnerId);
    }

    @IsTest
    static void unmatchedProductOnLeadStillGetsOneTask() {
        Lead lead = new Lead(LastName = 'Flow', Company = 'Zq Flow Lead Co',
            Email = 'flow@zq-flow.example.com', LeadSource = 'RFP');
        insert lead;
        Product_Enquiry__c pe = new Product_Enquiry__c(Lead__c = lead.Id,
            Product_Name_Raw__c = 'Zqunknownium', Match_Status__c = 'Unmatched', Quantity__c = 1);
        insert pe;
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :pe.Id]);
        System.assert(!RFP_NotificationRecipients.resolved.containsKey(pe.Id),
            'No bell per unmatched product: one consolidated bell per RFP Request.');
        System.assertEquals(UserInfo.getUserId(),
            [SELECT OwnerId FROM Task WHERE WhatId = :pe.Id].OwnerId, 'Task owner unchanged.');
    }
}