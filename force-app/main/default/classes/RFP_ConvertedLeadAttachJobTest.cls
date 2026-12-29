@IsTest
private class RFP_ConvertedLeadAttachJobTest {

    private static Lead convertLead(Lead lead) {
        return convertLead(lead, null);
    }

    private static Lead convertLead(Lead lead, Id accountId) {

        Database.LeadConvertResult result = tryConvert(lead, accountId);

        // With DMLOptions a failed conversion does not throw, so check it here.
        System.assert(
            result.isSuccess(),
            'Lead conversion failed: ' + result.getErrors()
        );

        return [
            SELECT Id, ConvertedAccountId, ConvertedContactId, ConvertedOpportunityId
            FROM Lead WHERE Id = :lead.Id
        ];
    }

    // accountId: an existing Account to convert into, or null to create a new one.
    private static Database.LeadConvertResult tryConvert(Lead lead, Id accountId) {

        LeadStatus status = [
            SELECT MasterLabel FROM LeadStatus
            WHERE IsConverted = true LIMIT 1
        ];

        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(lead.Id);
        lc.setConvertedStatus(status.MasterLabel);
        lc.setDoNotCreateOpportunity(false);

        if (accountId != null) {
            lc.setAccountId(accountId);
        }

        Database.DMLOptions options = new Database.DMLOptions();
        options.DuplicateRuleHeader.allowSave = true;

        return Database.convertLead(lc, options);
    }

    @IsTest
    static void testNewOpportunityGoesToExistingAccount() {

        Account existingAccount = new Account(Name = 'Repeat Customer Pvt Ltd');
        insert existingAccount;

        Contact existingContact = new Contact(
            LastName = 'Reddy',
            Email = 'repeat.customer@example.com',
            AccountId = existingAccount.Id
        );
        insert existingContact;

        Lead lead = new Lead(
            LastName = 'Reddy',
            // Same email, differently written company: the duplicate rule allows it.
            Company = 'Repeat Customer Private Limited',
            Email = 'repeat.customer@example.com',
            LeadSource = 'RFP'
        );
        insert lead;

        Test.startTest();
        Lead converted = convertLead(lead);
        Test.stopTest();

        Opportunity opp = [
            SELECT AccountId FROM Opportunity
            WHERE Id = :converted.ConvertedOpportunityId
        ];

        System.assertEquals(
            existingAccount.Id,
            opp.AccountId,
            'The new Opportunity must be under the existing Account.'
        );

        List<OpportunityContactRole> roles = [
            SELECT ContactId, IsPrimary
            FROM OpportunityContactRole
            WHERE OpportunityId = :converted.ConvertedOpportunityId
            AND IsPrimary = true
        ];

        System.assertEquals(1, roles.size());
        System.assertEquals(existingContact.Id, roles[0].ContactId);

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Account WHERE Id = :converted.ConvertedAccountId],
            'The duplicate Account created by the conversion is removed.'
        );
    }

    // RFP_Account_Duplicate_Rule blocks a new Account whose Name already exists,
    // so converting without choosing the existing Account must fail cleanly.
    @IsTest
    static void testSameAccountNameIsBlockedByDuplicateRule() {

        Account existingAccount = new Account(Name = 'Same Name Pharma Ltd');
        insert existingAccount;

        Lead lead = new Lead(
            LastName = 'Newperson',
            Company = 'Same Name Pharma Ltd',
            Email = 'new.person@example.com',
            LeadSource = 'RFP'
        );
        insert lead;

        Test.startTest();
        Database.LeadConvertResult result = tryConvert(lead, null);
        Test.stopTest();

        System.assertEquals(false, result.isSuccess(),
            'A second Account with the same Name must be blocked.');
        System.assertEquals(
            StatusCode.DUPLICATES_DETECTED,
            result.getErrors()[0].getStatusCode()
        );
        System.assertEquals(
            false,
            [SELECT IsConverted FROM Lead WHERE Id = :lead.Id].IsConverted
        );
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Account WHERE Name = 'Same Name Pharma Ltd']
        );
    }

    // The user picks the existing Account in the Convert dialog.
    @IsTest
    static void testNewPersonJoinsChosenExistingAccount() {

        Account existingAccount = new Account(Name = 'Same Name Pharma Ltd');
        insert existingAccount;

        Lead lead = new Lead(
            LastName = 'Newperson',
            Company = 'Same Name Pharma Ltd',
            Email = 'new.person@example.com',
            LeadSource = 'RFP'
        );
        insert lead;

        Test.startTest();
        Lead converted = convertLead(lead, existingAccount.Id);
        Test.stopTest();

        Opportunity opp = [
            SELECT AccountId FROM Opportunity
            WHERE Id = :converted.ConvertedOpportunityId
        ];

        System.assertEquals(existingAccount.Id, opp.AccountId);

        Contact c = [
            SELECT AccountId FROM Contact WHERE Id = :converted.ConvertedContactId
        ];

        System.assertEquals(existingAccount.Id, c.AccountId);

        System.assertEquals(
            1,
            [SELECT COUNT() FROM Account WHERE Id = :existingAccount.Id],
            'The existing Account must be kept.'
        );
    }

    @IsTest
    static void testNewCustomerIsLeftAlone() {

        Lead lead = new Lead(
            LastName = 'Brand New',
            Company = 'Brand New Pharma',
            Email = 'brand.new@example.com',
            LeadSource = 'RFP'
        );
        insert lead;

        Test.startTest();
        Lead converted = convertLead(lead);
        Test.stopTest();

        Opportunity opp = [
            SELECT AccountId FROM Opportunity
            WHERE Id = :converted.ConvertedOpportunityId
        ];

        System.assertEquals(converted.ConvertedAccountId, opp.AccountId);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Account WHERE Id = :converted.ConvertedAccountId]
        );
    }

    @IsTest
    static void testNonRfpLeadIsLeftAlone() {

        Account existingAccount = new Account(Name = 'Other Customer');
        insert existingAccount;

        insert new Contact(
            LastName = 'Other',
            Email = 'other.customer@example.com',
            AccountId = existingAccount.Id
        );

        Lead lead = new Lead(
            LastName = 'Other',
            Company = 'Other Customer Limited',
            Email = 'other.customer@example.com',
            LeadSource = 'Web'
        );
        insert lead;

        Test.startTest();
        Lead converted = convertLead(lead);
        Test.stopTest();

        Opportunity opp = [
            SELECT AccountId FROM Opportunity
            WHERE Id = :converted.ConvertedOpportunityId
        ];

        System.assertEquals(
            converted.ConvertedAccountId,
            opp.AccountId,
            'Only RFP Leads are attached to an existing Account.'
        );
    }
}