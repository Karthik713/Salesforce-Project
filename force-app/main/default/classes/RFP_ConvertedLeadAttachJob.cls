/**
 * RFP_ConvertedLeadAttachJob
 *
 * 21-Dec-2026
 *
 * Problem: converting an RFP Lead with the standard Convert dialog creates a NEW
 * Account and Contact even when the customer already exists (same email).
 *
 * Fix: right after an RFP Lead is converted, this job looks for the existing customer:
 *   A. a Contact with the same email on another Account, or, if there is none,
 *   B. an Account with the same Name (the Lead's Company).
 * If one exists and the conversion created a new Account instead of using it, then:
 *   1. moves the new Opportunity to the EXISTING Account,
 *   2. case A: makes the EXISTING Contact the primary Contact Role of that Opportunity,
 *      case B: moves the NEW Contact to the existing Account (the person is new),
 *   3. points the RFP Request(s) of the Lead to the existing Account / Contact,
 *   4. deletes the duplicate Account (and, in case A, the duplicate Contact) that the
 *      conversion just created, but only when they hold nothing else (they are
 *      recoverable from the Recycle Bin).
 *
 * Nothing is changed when the user already chose the existing Account / Contact in
 * the Convert dialog, when the customer is new, or for Leads that are not RFP Leads.
 * It runs after the conversion is saved, so a problem here can never block a conversion.
 * Each Lead is handled on its own: one failure does not affect the others.
 */
public with sharing class RFP_ConvertedLeadAttachJob implements Queueable {

    private static final String RFP_LEAD_SOURCE = 'RFP';

    // Set to false to keep the duplicate Account / Contact instead of deleting them.
    @TestVisible private static Boolean deleteDuplicates = true;

    private Set<Id> leadIds;

    public RFP_ConvertedLeadAttachJob(Set<Id> leadIds) {
        this.leadIds = leadIds;
    }

    // Called by RFP_LeadConversionTrigger. Never throws.
    public static void enqueue(List<Lead> convertedLeads) {
        try {
            Set<Id> ids = new Set<Id>();

            for (Lead l : convertedLeads) {
                if (l.IsConverted &&
                    l.LeadSource == RFP_LEAD_SOURCE &&
                    l.ConvertedContactId != null &&
                    l.ConvertedAccountId != null &&
                    l.ConvertedOpportunityId != null) {

                    ids.add(l.Id);
                }
            }

            if (ids.isEmpty() ||
                Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
                return;
            }

            System.enqueueJob(new RFP_ConvertedLeadAttachJob(ids));

        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,
                'RFP_ConvertedLeadAttachJob enqueue failed: ' + e.getMessage());
        }
    }

    public void execute(QueueableContext context) {

        List<Lead> leads = [
            SELECT Id, Email, CreatedDate,
                   ConvertedAccountId, ConvertedContactId, ConvertedOpportunityId
            FROM Lead
            WHERE Id IN :leadIds
            AND IsConverted = true
        ];

        if (leads.isEmpty()) {
            return;
        }

        Set<Id> convertedContactIds = new Set<Id>();
        Set<Id> convertedAccountIds = new Set<Id>();
        Set<String> emails = new Set<String>();

        for (Lead l : leads) {
            convertedContactIds.add(l.ConvertedContactId);
            convertedAccountIds.add(l.ConvertedAccountId);
            if (String.isNotBlank(l.Email)) {
                emails.add(l.Email.toLowerCase());
            }
        }

        Map<Id, Contact> convertedContacts = new Map<Id, Contact>([
            SELECT Id, AccountId, CreatedDate
            FROM Contact
            WHERE Id IN :convertedContactIds
        ]);

        Map<Id, Account> convertedAccounts = new Map<Id, Account>([
            SELECT Id, Name, CreatedDate
            FROM Account
            WHERE Id IN :convertedAccountIds
        ]);

        // Existing Accounts with the same Name, oldest first (case B).
        Set<String> accountNames = new Set<String>();
        for (Account a : convertedAccounts.values()) {
            accountNames.add(a.Name);
        }

        Map<String, List<Account>> accountsByName = new Map<String, List<Account>>();

        for (Account a : [
            SELECT Id, Name, CreatedDate
            FROM Account
            WHERE Name IN :accountNames
            AND Id NOT IN :convertedAccountIds
            ORDER BY CreatedDate ASC, Id ASC
        ]) {
            String key = a.Name.toLowerCase();

            if (!accountsByName.containsKey(key)) {
                accountsByName.put(key, new List<Account>());
            }

            accountsByName.get(key).add(a);
        }

        // Every Contact with one of these emails, oldest first.
        Map<String, List<Contact>> contactsByEmail = new Map<String, List<Contact>>();

        for (Contact c : [
            SELECT Id, AccountId, Email, CreatedDate
            FROM Contact
            WHERE Email IN :emails
            AND AccountId != null
            ORDER BY CreatedDate ASC, Id ASC
        ]) {
            String key = c.Email.toLowerCase();

            if (!contactsByEmail.containsKey(key)) {
                contactsByEmail.put(key, new List<Contact>());
            }

            contactsByEmail.get(key).add(c);
        }

        for (Lead l : leads) {

            Contact dupContact = convertedContacts.get(l.ConvertedContactId);
            Account dupAccount = convertedAccounts.get(l.ConvertedAccountId);

            if (dupContact == null || dupAccount == null) {
                continue; // already removed
            }

            // The user chose an existing Account / Contact in the Convert dialog:
            // they were created before the Lead, so there is nothing to fix.
            if (dupContact.CreatedDate < l.CreatedDate ||
                dupAccount.CreatedDate < l.CreatedDate) {
                continue;
            }

            Contact existing = null;

            List<Contact> sameEmail = String.isNotBlank(l.Email)
                ? contactsByEmail.get(l.Email.toLowerCase())
                : null;

            if (sameEmail != null) {
                for (Contact c : sameEmail) {
                    if (c.Id != dupContact.Id &&
                        c.AccountId != dupAccount.Id) {
                        existing = c;
                        break; // oldest first
                    }
                }
            }

            // Case B: no Contact with this email, but an Account with the same Name.
            Id existingAccountId = existing != null ? existing.AccountId : null;

            if (existing == null) {
                List<Account> sameName = accountsByName.get(dupAccount.Name.toLowerCase());

                if (sameName != null) {
                    for (Account a : sameName) {
                        if (a.CreatedDate < dupAccount.CreatedDate) {
                            existingAccountId = a.Id;
                            break; // oldest first
                        }
                    }
                }
            }

            if (existingAccountId == null) {
                continue; // a new customer
            }

            attach(l, dupContact, dupAccount, existing, existingAccountId);
        }
    }

    private static void attach(
        Lead lead,
        Contact dupContact,
        Account dupAccount,
        Contact existing,          // null in case B (same Account Name, new person)
        Id existingAccountId
    ) {
        Savepoint sp = Database.setSavepoint();

        try {

            // 1. The new Opportunity goes under the existing Account.
            update new Opportunity(
                Id = lead.ConvertedOpportunityId,
                AccountId = existingAccountId
            );

            // 2. Contact.
            if (existing != null) {
                // Case A: the existing Contact becomes the primary Contact Role.
                String role = null;

                for (OpportunityContactRole r : [
                    SELECT Role
                    FROM OpportunityContactRole
                    WHERE OpportunityId = :lead.ConvertedOpportunityId
                    AND ContactId = :dupContact.Id
                    LIMIT 1
                ]) {
                    role = r.Role;
                }

                insert new OpportunityContactRole(
                    OpportunityId = lead.ConvertedOpportunityId,
                    ContactId = existing.Id,
                    Role = role,
                    IsPrimary = true
                );
            } else {
                // Case B: a new person at an existing company: the new Contact moves over.
                update new Contact(Id = dupContact.Id, AccountId = existingAccountId);
            }

            // 3. The RFP Request(s) of the Lead follow the existing customer.
            List<RFP_Request__c> requests = [
                SELECT Id, Account__c, Contact__c
                FROM RFP_Request__c
                WHERE Lead__c = :lead.Id
            ];

            for (RFP_Request__c request : requests) {
                request.Account__c = existingAccountId;
                request.Contact__c = existing != null ? existing.Id : dupContact.Id;
            }

            if (!requests.isEmpty()) {
                update requests;
            }

        } catch (Exception e) {
            Database.rollback(sp);
            System.debug(LoggingLevel.ERROR,
                'RFP attach to existing customer failed for Lead ' + lead.Id +
                ': ' + e.getMessage());
            return;
        }

        // 4. Remove the duplicate Account and Contact. Done separately so that a
        //    problem here keeps the steps above.
        if (!deleteDuplicates) {
            return;
        }

        Savepoint spDelete = Database.setSavepoint();

        try {

            Integer otherContacts = [
                SELECT COUNT() FROM Contact
                WHERE AccountId = :dupAccount.Id AND Id != :dupContact.Id
            ];
            Integer opportunities = [
                SELECT COUNT() FROM Opportunity
                WHERE AccountId = :dupAccount.Id
            ];
            Integer cases = [
                SELECT COUNT() FROM Case
                WHERE AccountId = :dupAccount.Id
            ];

            // In case B the Contact has already moved, so it is not counted or deleted.
            if (otherContacts == 0 && opportunities == 0 && cases == 0) {
                if (existing != null) {
                    delete dupContact;
                }
                delete dupAccount;
            }

        } catch (Exception e) {
            Database.rollback(spDelete);
            System.debug(LoggingLevel.WARN,
                'RFP duplicate Account / Contact not deleted for Lead ' + lead.Id +
                ': ' + e.getMessage());
        }
    }
}