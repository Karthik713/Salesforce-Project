public class RFP_CustomerMatchingService {

    public class MatchingInput {
        @InvocableVariable(label='RFP Request ID' required=true)
        public Id rfpRequestId;

        // NEW (optional): the Email Message being processed. Used to count only
        // the current incoming enquiry in the acknowledgement email and to move
        // only that message's Product Enquiries onto the right Opportunity.
        @InvocableVariable(label='Source Email Message ID' required=false)
        public Id sourceMessageId;
    }

    public class MatchingOutput {
        @InvocableVariable(label='Success')
        public Boolean success;

        @InvocableVariable(label='Message')
        public String message;

        @InvocableVariable(label='RFP Request ID')
        public Id rfpRequestId;
    }

    @InvocableMethod(
        label='Match RFP Customer'
        description='Finds or creates the appropriate Lead or links an existing Contact or Opportunity.'
    )
    public static List<MatchingOutput> matchCustomers(
        List<MatchingInput> requests
    ) {

        List<MatchingOutput> results = new List<MatchingOutput>();
        Set<Id> requestIds = new Set<Id>();
        Set<Id> currentMessageIds = new Set<Id>();

        if (requests == null || requests.isEmpty()) {
            return results;
        }

        for (MatchingInput input : requests) {
            if (input != null && input.rfpRequestId != null) {
                requestIds.add(input.rfpRequestId);
            }
            if (input != null && input.sourceMessageId != null) {
                currentMessageIds.add(input.sourceMessageId);
            }
        }

        Map<Id, RFP_Request__c> requestMap =
            new Map<Id, RFP_Request__c>([
                SELECT Id,Name,
                       OwnerId,
                       Requester_Email__c,
                       Requester_Name__c,
                       Requester_First_Name__c,
                       Requester_Last_Name__c,
                       Requester_Phone__c,
                       Company_Name__c,
                       Email_Thread__c,
                       Lead__c,
                       Opportunity__c,
                       Contact__c,
                       Account__c
                FROM RFP_Request__c
                WHERE Id IN :requestIds
            ]);

        // Used to save only the RFP Requests that this run changes.
        Map<Id, RFP_Request__c> originalRequests =
            new Map<Id, RFP_Request__c>(requestMap.values().deepClone(true));

        // =====================================================================
        // RULE 1 (NEW): Follow-up enquiries on a thread that already has a
        // converted Lead and/or an Opportunity.
        //
        // The RFP Request of a thread is reused for every reply. After Lead
        // conversion it still holds only the Lead, so the reply was never
        // linked to the Opportunity. Here we:
        //   - take Contact, Account and Opportunity from the converted Lead;
        //   - reuse the Opportunity when it is open (Scenario A);
        //   - when it is closed (Closed Won / Closed Lost) reuse another open
        //     Opportunity of the same Contact/Account, otherwise create exactly
        //     one new Opportunity under the existing Account (Scenario B).
        // A closed Opportunity is never modified.
        // =====================================================================

        Set<Id> followUpRequestIds = new Set<Id>();
        Set<Id> openOpportunityIds = new Set<Id>();

        Set<Id> leadIds = new Set<Id>();
        Set<Id> currentOppIds = new Set<Id>();

        for (RFP_Request__c rfp : requestMap.values()) {
            if (rfp.Lead__c != null) {
                leadIds.add(rfp.Lead__c);
            }
            if (rfp.Opportunity__c != null) {
                currentOppIds.add(rfp.Opportunity__c);
            }
        }

        Map<Id, Lead> convertedLeads = new Map<Id, Lead>();

        if (!leadIds.isEmpty()) {

            for (Lead convertedLead : [
                SELECT Id,
                       ConvertedContactId,
                       ConvertedAccountId,
                       ConvertedOpportunityId
                FROM Lead
                WHERE Id IN :leadIds
                AND IsConverted = true
            ]) {

                convertedLeads.put(convertedLead.Id, convertedLead);

                if (convertedLead.ConvertedOpportunityId != null) {
                    currentOppIds.add(convertedLead.ConvertedOpportunityId);
                }
            }
        }

        Map<Id, Opportunity> currentOpps = new Map<Id, Opportunity>();

        if (!currentOppIds.isEmpty()) {
            currentOpps = new Map<Id, Opportunity>([
                SELECT Id,
                       Name,
                       AccountId,
                       IsClosed,
                       Pricebook2Id,
                       CurrencyIsoCode
                FROM Opportunity
                WHERE Id IN :currentOppIds
            ]);
        }

        List<RFP_Request__c> needAlternative =
            new List<RFP_Request__c>();

        // request Id -> the closed Opportunity it was pointing to
        Map<Id, Opportunity> closedOppByRequest =
            new Map<Id, Opportunity>();

        for (RFP_Request__c rfp : requestMap.values()) {

            Lead convertedLead = rfp.Lead__c != null
                ? convertedLeads.get(rfp.Lead__c)
                : null;

            if (convertedLead == null && rfp.Opportunity__c == null) {
                continue;
            }

            followUpRequestIds.add(rfp.Id);

            if (convertedLead != null) {

                if (rfp.Contact__c == null) {
                    rfp.Contact__c = convertedLead.ConvertedContactId;
                }

                if (rfp.Account__c == null) {
                    rfp.Account__c = convertedLead.ConvertedAccountId;
                }
            }

            Id currentOppId = rfp.Opportunity__c != null
                ? rfp.Opportunity__c
                : (convertedLead != null
                    ? convertedLead.ConvertedOpportunityId
                    : null);

            Opportunity currentOpp = currentOppId == null
                ? null
                : currentOpps.get(currentOppId);

            // Scenario A: the Opportunity is open, reuse it.
            if (currentOpp != null && !currentOpp.IsClosed) {

                rfp.Opportunity__c = currentOpp.Id;
                openOpportunityIds.add(currentOpp.Id);

                if (rfp.Account__c == null) {
                    rfp.Account__c = currentOpp.AccountId;
                }

                continue;
            }

            // Scenario B: closed (or not found) - look for another one.
            if (currentOpp != null && rfp.Account__c == null) {
                rfp.Account__c = currentOpp.AccountId;
            }

            needAlternative.add(rfp);
            closedOppByRequest.put(rfp.Id, currentOpp);
        }

        if (!needAlternative.isEmpty()) {

            Set<Id> altContactIds = new Set<Id>();
            Set<Id> altAccountIds = new Set<Id>();

            for (RFP_Request__c rfp : needAlternative) {

                if (rfp.Contact__c != null) {
                    altContactIds.add(rfp.Contact__c);
                }

                if (rfp.Account__c != null) {
                    altAccountIds.add(rfp.Account__c);
                }
            }

            // Another open Opportunity of the same Contact (via Contact Role).

            Map<Id, Opportunity> openByContact =
                new Map<Id, Opportunity>();

            if (!altContactIds.isEmpty()) {

                for (OpportunityContactRole ocr : [
                    SELECT ContactId,
                           OpportunityId,
                           Opportunity.AccountId,
                           Opportunity.Pricebook2Id,
                           Opportunity.CurrencyIsoCode
                    FROM OpportunityContactRole
                    WHERE ContactId IN :altContactIds
                    AND Opportunity.IsClosed = false
                    ORDER BY Opportunity.LastModifiedDate DESC
                ]) {

                    if (!openByContact.containsKey(ocr.ContactId)) {
                        openByContact.put(
                            ocr.ContactId,
                            new Opportunity(
                                Id = ocr.OpportunityId,
                                AccountId = ocr.Opportunity.AccountId
                            )
                        );
                    }
                }
            }

            // Another open Opportunity of the same Account.

            Map<Id, Opportunity> openByAccount =
                new Map<Id, Opportunity>();

            Map<Id, Account> altAccounts = new Map<Id, Account>();

            if (!altAccountIds.isEmpty()) {

                for (Opportunity opp : [
                    SELECT Id, AccountId
                    FROM Opportunity
                    WHERE AccountId IN :altAccountIds
                    AND IsClosed = false
                    ORDER BY LastModifiedDate DESC
                ]) {

                    if (!openByAccount.containsKey(opp.AccountId)) {
                        openByAccount.put(opp.AccountId, opp);
                    }
                }

                altAccounts = new Map<Id, Account>([
                    SELECT Id, Name, OwnerId
                    FROM Account
                    WHERE Id IN :altAccountIds
                ]);
            }

            // One new Opportunity per Account in this run, even when several
            // products (or requests) need it.

            Map<Id, Opportunity> newOppByAccount =
                new Map<Id, Opportunity>();

            List<Opportunity> newOpps = new List<Opportunity>();
            List<RFP_Request__c> requestsForNewOpp =
                new List<RFP_Request__c>();

            Id standardPricebookId = null;

            for (RFP_Request__c rfp : needAlternative) {

                Opportunity found = rfp.Contact__c != null
                    ? openByContact.get(rfp.Contact__c)
                    : null;

                if (found == null && rfp.Account__c != null) {
                    found = openByAccount.get(rfp.Account__c);
                }

                if (found != null) {

                    rfp.Opportunity__c = found.Id;
                    openOpportunityIds.add(found.Id);
                    continue;
                }

                Account acc = rfp.Account__c != null
                    ? altAccounts.get(rfp.Account__c)
                    : null;

                if (acc == null) {
                    // No Account to create an Opportunity under.
                    continue;
                }

                if (!newOppByAccount.containsKey(acc.Id)) {

                    Opportunity closedOpp =
                        closedOppByRequest.get(rfp.Id);

                    Id pricebookId = closedOpp != null
                        ? closedOpp.Pricebook2Id
                        : null;

                    if (pricebookId == null) {

                        if (standardPricebookId == null) {
                            standardPricebookId = getStandardPricebookId();
                        }

                        pricebookId = standardPricebookId;
                    }

                    Opportunity newOpp = new Opportunity(
                        Name = (rfp.Name + ' - ' + acc.Name).abbreviate(120),
                        AccountId = acc.Id,
                        OwnerId = acc.OwnerId,
                        StageName = 'Prospecting',
                        CloseDate = Date.today().addDays(30),
                        Pricebook2Id = pricebookId
                    );

                    if (closedOpp != null &&
                        closedOpp.CurrencyIsoCode != null) {

                        newOpp.CurrencyIsoCode =
                            closedOpp.CurrencyIsoCode;
                    }

                    newOppByAccount.put(acc.Id, newOpp);
                    newOpps.add(newOpp);
                }

                requestsForNewOpp.add(rfp);
            }

            if (!newOpps.isEmpty()) {

                insert newOpps;

                List<OpportunityContactRole> roles =
                    new List<OpportunityContactRole>();

                Set<String> roleKeys = new Set<String>();

                for (RFP_Request__c rfp : requestsForNewOpp) {

                    Opportunity created =
                        newOppByAccount.get(rfp.Account__c);

                    rfp.Opportunity__c = created.Id;
                    openOpportunityIds.add(created.Id);

                    if (rfp.Contact__c != null) {

                        String roleKey =
                            String.valueOf(created.Id) + ':' +
                            String.valueOf(rfp.Contact__c);

                        if (roleKeys.add(roleKey)) {

                            roles.add(new OpportunityContactRole(
                                OpportunityId = created.Id,
                                ContactId = rfp.Contact__c,
                                IsPrimary = true
                            ));
                        }
                    }
                }

                if (!roles.isEmpty()) {
                    insert roles;
                }
            }
        }

        Set<String> requesterEmails = new Set<String>();

        for (RFP_Request__c rfp : requestMap.values()) {
            if (rfp.Lead__c == null &&
                rfp.Opportunity__c == null &&
                rfp.Contact__c == null &&
                !String.isBlank(rfp.Requester_Email__c)) {

                requesterEmails.add(rfp.Requester_Email__c.trim().toLowerCase());
            }
        }

        // RULE 2: Find existing Lead using email only.

        Map<String, Lead> leadByEmail = new Map<String, Lead>();

        if (!requesterEmails.isEmpty()) {

            for (Lead existingLead : [
                SELECT Id, Email, LastModifiedDate
                FROM Lead
                WHERE Email IN :requesterEmails
                AND IsConverted = false
                ORDER BY LastModifiedDate DESC
            ]) {

                if (String.isBlank(existingLead.Email)) {
                    continue;
                }

                String leadEmail = existingLead.Email.trim().toLowerCase();

                if (requesterEmails.contains(leadEmail) &&
                    !leadByEmail.containsKey(leadEmail)) {

                    leadByEmail.put(leadEmail, existingLead);
                }
            }
        }

        for (RFP_Request__c rfp : requestMap.values()) {

            if (rfp.Lead__c != null ||
                rfp.Opportunity__c != null ||
                rfp.Contact__c != null ||
                String.isBlank(rfp.Requester_Email__c)) {
                continue;
            }

            Lead matchedLead =
                leadByEmail.get(rfp.Requester_Email__c.trim().toLowerCase());

            if (matchedLead != null) {
                rfp.Lead__c = matchedLead.Id;
            }
        }

        // RULE 3: Find existing Contact using email.

        Set<String> contactSearchEmails = new Set<String>();

        for (RFP_Request__c rfp : requestMap.values()) {
            if (rfp.Lead__c == null &&
                rfp.Opportunity__c == null &&
                rfp.Contact__c == null &&
                !String.isBlank(rfp.Requester_Email__c)) {

                contactSearchEmails.add(rfp.Requester_Email__c.trim().toLowerCase());
            }
        }

        Map<String, Contact> contactByEmail =
            new Map<String, Contact>();

        Set<Id> contactIds = new Set<Id>();
        Set<Id> accountIds = new Set<Id>();

        if (!contactSearchEmails.isEmpty()) {

            for (Contact con : [
                SELECT Id, Name, Email, AccountId
                FROM Contact
                WHERE Email IN :contactSearchEmails
                ORDER BY LastModifiedDate DESC
            ]) {

                if (String.isBlank(con.Email)) {
                    continue;
                }

                String contactEmail = con.Email.trim().toLowerCase();

                if (contactSearchEmails.contains(contactEmail) &&
                    !contactByEmail.containsKey(contactEmail)) {

                    contactByEmail.put(contactEmail, con);
                    contactIds.add(con.Id);

                    if (con.AccountId != null) {
                        accountIds.add(con.AccountId);
                    }
                }
            }
        }

        // First preference: Open Opportunity through OCR.

        Map<Id, Opportunity> opportunityByContact =
            new Map<Id, Opportunity>();

        if (!contactIds.isEmpty()) {

            for (OpportunityContactRole ocr : [
                SELECT ContactId,
                       OpportunityId,
                       Opportunity.AccountId,
                       Opportunity.IsClosed,
                       Opportunity.LastModifiedDate
                FROM OpportunityContactRole
                WHERE ContactId IN :contactIds
                AND Opportunity.IsClosed = false
                ORDER BY Opportunity.LastModifiedDate DESC
            ]) {

                if (!opportunityByContact.containsKey(ocr.ContactId)) {
                    opportunityByContact.put(
                        ocr.ContactId,
                        new Opportunity(
                            Id = ocr.OpportunityId,
                            AccountId = ocr.Opportunity.AccountId
                        )
                    );
                }
            }
        }

        // Second preference: Open Opportunity through Account.

        Map<Id, Opportunity> opportunityByAccount =
            new Map<Id, Opportunity>();

        if (!accountIds.isEmpty()) {

            for (Opportunity opp : [
                SELECT Id, AccountId
                FROM Opportunity
                WHERE AccountId IN :accountIds
                AND IsClosed = false
                ORDER BY LastModifiedDate DESC
            ]) {

                if (!opportunityByAccount.containsKey(opp.AccountId)) {
                    opportunityByAccount.put(opp.AccountId, opp);
                }
            }
        }

        // Link matched Contact, Account and Open Opportunity.

        for (RFP_Request__c rfp : requestMap.values()) {

            if (rfp.Lead__c != null ||
                rfp.Opportunity__c != null ||
                rfp.Contact__c != null ||
                String.isBlank(rfp.Requester_Email__c)) {
                continue;
            }

            Contact matchedContact =
                contactByEmail.get(rfp.Requester_Email__c.trim().toLowerCase());

            if (matchedContact == null) {
                continue;
            }

            rfp.Contact__c = matchedContact.Id;
            rfp.Account__c = matchedContact.AccountId;

            Opportunity matchedOpportunity =
                opportunityByContact.get(matchedContact.Id);

            if (matchedOpportunity == null &&
                matchedContact.AccountId != null) {

                matchedOpportunity =
                    opportunityByAccount.get(matchedContact.AccountId);
            }

            if (matchedOpportunity != null) {
                rfp.Opportunity__c = matchedOpportunity.Id;
            }
        }

        // Get Account names for new Opportunity creation.

        Map<Id, Account> accountsById = new Map<Id, Account>();

        if (!accountIds.isEmpty()) {
            accountsById = new Map<Id, Account>([
                SELECT Id, Name, OwnerId
                FROM Account
                WHERE Id IN :accountIds
            ]);
        }

        // RULE 3B: Create a new Opportunity when Contact and Account
        // exist but no open Opportunity was found.

        List<Opportunity> opportunitiesToCreate = new List<Opportunity>();
        List<Id> opportunityRequestIds = new List<Id>();
        List<Id> opportunityContactIds = new List<Id>();

        for (RFP_Request__c rfp : requestMap.values()) {

            if (rfp.Lead__c != null ||
                rfp.Contact__c == null ||
                rfp.Account__c == null ||
                rfp.Opportunity__c != null ||
                followUpRequestIds.contains(rfp.Id)) {
                continue;
            }

            Account matchedAccount = accountsById.get(rfp.Account__c);

            if (matchedAccount == null) {
                continue;
            }

            Opportunity newOpportunity = new Opportunity(
                Name = rfp.Name + ' - ' + matchedAccount.Name,
                AccountId = rfp.Account__c,
                OwnerId = matchedAccount.OwnerId,
                StageName = 'Prospecting',
                CloseDate = Date.today().addDays(30)
            );

            opportunitiesToCreate.add(newOpportunity);
            opportunityRequestIds.add(rfp.Id);
            opportunityContactIds.add(rfp.Contact__c);
        }

        if (!opportunitiesToCreate.isEmpty()) {

            insert opportunitiesToCreate;

            List<OpportunityContactRole> contactRoles =
                new List<OpportunityContactRole>();

            for (Integer i = 0; i < opportunitiesToCreate.size(); i++) {

                RFP_Request__c rfp =
                    requestMap.get(opportunityRequestIds[i]);

                // Link new Opportunity to RFP Request.
                rfp.Opportunity__c = opportunitiesToCreate[i].Id;

                // Link matched Contact to new Opportunity.
                contactRoles.add(new OpportunityContactRole(
                    OpportunityId = opportunitiesToCreate[i].Id,
                    ContactId = opportunityContactIds[i],
                    IsPrimary = true
                ));
            }

            if (!contactRoles.isEmpty()) {
                insert contactRoles;
            }
        }

        // RULE 4: Create Lead if no Lead, Contact or Opportunity exists.

        List<Lead> leadsToInsert = new List<Lead>();
        List<Id> leadRequestIds = new List<Id>();

        for (RFP_Request__c rfp : requestMap.values()) {

            if (rfp.Lead__c != null ||
                rfp.Contact__c != null ||
                rfp.Opportunity__c != null) {
                continue;
            }

            String firstName = rfp.Requester_First_Name__c;
            String lastName = rfp.Requester_Last_Name__c;

            // Use Requester Name as fallback.

            if (String.isBlank(lastName) &&
                !String.isBlank(rfp.Requester_Name__c)) {

                List<String> nameParts =
                    rfp.Requester_Name__c.trim().split('\\s+');

                if (nameParts.size() > 1) {

                    if (String.isBlank(firstName)) {
                        firstName = nameParts[0];
                    }

                    List<String> remainingParts =
                        new List<String>();

                    for (Integer i = 1; i < nameParts.size(); i++) {
                        remainingParts.add(nameParts[i]);
                    }

                    lastName = String.join(remainingParts, ' ');

                } else if (String.isBlank(firstName)) {

                    lastName = nameParts[0];
                }
            }

            // If Last Name is still missing, use First Name.
            // Salesforce requires Lead Last Name.

            if (String.isBlank(lastName) &&
                !String.isBlank(firstName)) {

                lastName = firstName;
                firstName = null;
            }

            // No name in the email: use the mailbox name, so that the enquiry
            // still gets a Lead.
            if (String.isBlank(lastName) &&
                !String.isBlank(rfp.Requester_Email__c)) {
                lastName = rfp.Requester_Email__c.substringBefore('@').left(80);
            }

            if (String.isBlank(lastName)) {
                continue;
            }

            // Derive Company when extracted company is missing.

            String companyName = rfp.Company_Name__c;

            if (String.isBlank(companyName)) {
                companyName = getLeadCompany(
                    rfp.Requester_Email__c
                );
            }

            Lead newLead = new Lead(
                FirstName = firstName,
                LastName = lastName,
                Email = rfp.Requester_Email__c,
                Phone = rfp.Requester_Phone__c,
                Company = companyName,
                LeadSource = 'RFP',
                Status = 'New',
                OwnerId = rfp.OwnerId
            );

            leadsToInsert.add(newLead);
            leadRequestIds.add(rfp.Id);
        }

        // RFP Requests whose Lead was created in this run (Rule 4 only).
        Set<Id> newLeadRequestIds = new Set<Id>();
        Map<Id, String> requestNameByLead = new Map<Id, String>();

        if (!leadsToInsert.isEmpty()) {

            // 23-Dec-2026: every extracted customer and company detail of the
            // thread (title, mobile, website, address, summary ...) is put on
            // the new Lead. Never throws.
            RFP_FieldMappingService.prepareNewLeads(
                leadsToInsert, leadRequestIds
            );

            // Round Robin: sets the owner; rfp.OwnerId remains only when no
            // assignment member is eligible.
            RFP_LeadAssignmentService.insertLeads(leadsToInsert);

            Set<Id> newlyCreatedLeadIds = new Set<Id>();

            for (Integer i = 0; i < leadsToInsert.size(); i++) {

                RFP_Request__c rfp =
                    requestMap.get(leadRequestIds[i]);

                rfp.Lead__c = leadsToInsert[i].Id;

                newlyCreatedLeadIds.add(leadsToInsert[i].Id);

                newLeadRequestIds.add(rfp.Id);
                requestNameByLead.put(leadsToInsert[i].Id, rfp.Name);
            }

            // The Lead-created bell notification is now part of the ONE consolidated
            // notification sent after all products are processed
            // (sendConsolidatedLeadNotifications). Old call kept for reference:
            // sendLeadCreatedNotifications(newlyCreatedLeadIds, requestNameByLead);
        }

        // Update RFP Requests.

        if (!requestMap.isEmpty()) {
            List<RFP_Request__c> changedRequests = new List<RFP_Request__c>();
            for (RFP_Request__c rfp : requestMap.values()) {
                RFP_Request__c original = originalRequests.get(rfp.Id);
                if (rfp.Lead__c != original.Lead__c ||
                    rfp.Contact__c != original.Contact__c ||
                    rfp.Account__c != original.Account__c ||
                    rfp.Opportunity__c != original.Opportunity__c) {
                    changedRequests.add(rfp);
                }
            }
            update changedRequests;
        }

        // Customer acknowledgement for newly created Leads only.
        // Runs after the Request is linked to the Lead; never throws.
        if (!newLeadRequestIds.isEmpty()) {
            sendLeadAcknowledgements(newLeadRequestIds);
        }

        // Link Product Enquiries to Lead or Opportunity.

        List<Product_Enquiry__c> enquiriesToUpdate =
            new List<Product_Enquiry__c>();

        // Collect PEs belonging to existing Opportunities.
        Set<Id> existingOpportunityPeIds = new Set<Id>();

        // Collect PEs linked to the Opportunity for the first time in this run.
        // The Opportunity Product handler uses this to report unmatched products
        // and failures only once, so a repeated email never repeats a notification.
        Set<Id> newlyLinkedOpportunityPeIds = new Set<Id>();

        for (Product_Enquiry__c pe : [
            SELECT Id,
                   RFP_Request__c,
                   Lead__c,
                   Opportunity__c,
                   Opportunity_Line_Item_Id__c,
                   Source_Message__c
            FROM Product_Enquiry__c
            WHERE RFP_Request__c IN :requestIds
        ]) {

            RFP_Request__c rfp =
                requestMap.get(pe.RFP_Request__c);

            if (rfp == null) {
                continue;
            }

            Boolean changed = false;

            if (rfp.Lead__c != null &&
                pe.Lead__c != rfp.Lead__c) {

                pe.Lead__c = rfp.Lead__c;
                changed = true;
            }

            Boolean followUp = followUpRequestIds.contains(rfp.Id);

            // A follow-up request may only use an Opportunity that is open.
            Boolean opportunityUsable =
                rfp.Opportunity__c != null &&
                (!followUp ||
                    openOpportunityIds.contains(rfp.Opportunity__c));

            if (opportunityUsable &&
                pe.Opportunity__c != rfp.Opportunity__c) {

                // Enquiries without an Opportunity are linked. An enquiry of
                // the CURRENT email that was pointed at a previous (e.g. closed)
                // Opportunity and has no Opportunity Product yet is moved.
                // Enquiries of earlier emails are never moved.
                Boolean isCurrentMessage =
                    pe.Source_Message__c != null &&
                    currentMessageIds.contains(pe.Source_Message__c);

                if (pe.Opportunity__c == null ||
                    (isCurrentMessage &&
                     String.isBlank(pe.Opportunity_Line_Item_Id__c))) {

                    pe.Opportunity__c = rfp.Opportunity__c;
                    changed = true;

                    if (rfp.Lead__c == null || followUp) {
                        newlyLinkedOpportunityPeIds.add(pe.Id);
                    }
                }
            }

            if (changed) {
                enquiriesToUpdate.add(pe);
            }

            // Existing Opportunity path.
            // A request with a Lead that is not converted is not included.
            if (opportunityUsable &&
                (rfp.Lead__c == null || followUp) &&
                pe.Opportunity__c == rfp.Opportunity__c) {

                existingOpportunityPeIds.add(pe.Id);
            }
        }

        if (!enquiriesToUpdate.isEmpty()) {
            update enquiriesToUpdate;
        }


        // Create Opportunity Products for matched PEs
        // linked to existing Opportunities.
        if (!existingOpportunityPeIds.isEmpty()) {
            RFP_OpportunityProductHandler.createOpportunityProductsForExisting(
                existingOpportunityPeIds,
                newlyLinkedOpportunityPeIds
            );
        }

        // 23-Dec-2026: details that arrived with this email fill the MISSING
        // fields of the open Lead, or of the Contact, Account and open
        // Opportunity when the Lead is converted or the customer already
        // exists. Existing values are kept. Never breaks the processing.
        RFP_FieldMappingService.syncRelatedRecords(
            requestIds, newLeadRequestIds
        );

        // Consolidated Lead notification (NEW): ONE bell notification per RFP
        // Request, only after every product is processed and linked. Never
        // breaks the processing.

        try {

            sendConsolidatedLeadNotifications(
                requests, requestMap, newLeadRequestIds, followUpRequestIds
            );

        } catch (Exception e) {

            System.debug(
                LoggingLevel.ERROR,
                'RFP consolidated Lead notification failed: ' +
                e.getMessage()
            );
        }

        // Acknowledgement email (NEW).
        // Only after everything above succeeded, only for an existing Contact,
        // only for the current email message. Never breaks the processing.

        Map<Id, Id> ackMessageByRequest = new Map<Id, Id>();

        for (MatchingInput input : requests) {

            if (input == null ||
                input.rfpRequestId == null ||
                input.sourceMessageId == null ||
                !requestMap.containsKey(input.rfpRequestId)) {
                continue;
            }

            if (requestMap.get(input.rfpRequestId).Contact__c != null) {
                ackMessageByRequest.put(
                    input.rfpRequestId,
                    input.sourceMessageId
                );
            }
        }

        if (!ackMessageByRequest.isEmpty()) {

            try {

                RFP_EnquiryAcknowledgementService.sendAcknowledgements(
                    ackMessageByRequest
                );

            } catch (Exception e) {

                System.debug(
                    LoggingLevel.ERROR,
                    'RFP acknowledgement email failed: ' +
                    e.getMessage()
                );
            }
        }

        // Return results.

        for (MatchingInput input : requests) {

            MatchingOutput output = new MatchingOutput();
            output.success = false;

            if (input == null || input.rfpRequestId == null) {

                output.message = 'RFP Request ID is missing.';

            } else if (!requestMap.containsKey(input.rfpRequestId)) {

                output.message = 'RFP Request was not found.';

            } else {

                RFP_Request__c rfp =
                    requestMap.get(input.rfpRequestId);

                output.success = true;
                output.rfpRequestId = input.rfpRequestId;

                if (followUpRequestIds.contains(rfp.Id) &&
                    rfp.Opportunity__c != null) {

                    output.message =
                        'Existing Contact and Opportunity linked to RFP Request and Product Enquiries.';

                } else if (rfp.Lead__c != null) {

                    output.message =
                        'Lead linked to RFP Request and Product Enquiries.';

                } else if (rfp.Opportunity__c != null) {

                    output.message =
                        'Contact and Opportunity linked to RFP Request and Product Enquiries.';

                } else if (rfp.Contact__c != null) {

                    output.message =
                        'Existing Contact and Account linked. No open Opportunity found.';

                } else {

                    output.message =
                        'No Lead created. Check whether requester Last Name is available.';
                }
            }

            results.add(output);
        }

        return results;
    }

    private static Id getStandardPricebookId() {

        if (Test.isRunningTest()) {
            return Test.getStandardPricebookId();
        }

        List<Pricebook2> standardPricebooks = [
            SELECT Id
            FROM Pricebook2
            WHERE IsStandard = true
            LIMIT 1
        ];

        return standardPricebooks.isEmpty()
            ? null
            : standardPricebooks[0].Id;
    }

    // Send Salesforce bell notification to newly created Lead owners.

    private static void sendLeadCreatedNotifications(
        Set<Id> leadIds,
        Map<Id, String> requestNameByLead // for the notification text
    ) {

        if (leadIds == null || leadIds.isEmpty()) {
            return;
        }

        List<CustomNotificationType> notificationTypes = [
            SELECT Id
            FROM CustomNotificationType
            WHERE DeveloperName = 'RFP_Lead_Created'
            LIMIT 1
        ];

        if (notificationTypes.isEmpty()) {
            System.debug('RFP Lead notification type not found.');
            return;
        }

        CustomNotificationType notificationType =
            notificationTypes[0];

        List<Lead> createdLeads = [
            SELECT Id, Name, Company, OwnerId
            FROM Lead
            WHERE Id IN :leadIds
        ];

        Map<Id, Id> ownerByLead = new Map<Id, Id>();
        for (Lead newLead : createdLeads) {
            ownerByLead.put(newLead.Id, newLead.OwnerId);
        }
        Map<Id, Set<String>> recipients =
            RFP_NotificationRecipients.resolve(ownerByLead);

        for (Lead newLead : createdLeads) {

            // Custom notifications must be sent to a User.
            if (newLead.OwnerId == null ||
                !String.valueOf(newLead.OwnerId).startsWith('005')) {
                continue;
            }

            try {

                Messaging.CustomNotification notification =
                    new Messaging.CustomNotification();

                notification.setNotificationTypeId(
                    notificationType.Id
                );

                notification.setTitle('New RFP Lead Created');

                String rfpNumber = requestNameByLead.get(newLead.Id);

                String body =
                    'A new RFP Lead has been created: ' +
                    newLead.Name +
                    '. Company: ' + newLead.Company +
                    (String.isBlank(rfpNumber) ? '' : '. RFP Request: ' + rfpNumber);

                notification.setBody(body);

                notification.setTargetId(newLead.Id);

                notification.send(recipients.get(newLead.Id));

                leadNotificationsSent++;
                leadNotificationBodies.add(body);

            } catch (Exception e) {

                System.debug(
                    'RFP Lead notification failed: ' +
                    e.getMessage()
                );
                RFP_EmailProcessingQueueable.logFailure(
                    'Notification',
                    newLead.Id,
                    'Lead notification failed: ' + e.getMessage()
                );
            }
        }
    }

    // ------------------------------------------------------------------
    // CONSOLIDATED LEAD NOTIFICATION
    // One bell notification per RFP Request / email message, sent after ALL
    // products of the email were processed and linked. It replaces the
    // separate "New RFP Lead Created" notification and the one-per-product
    // unmatched notifications.
    //   Case 1: Lead created in this run          -> all products of the email
    //   Case 2: existing UNCONVERTED Lead reused  -> only products that are
    //           new in this email (a repeated pending product is moved to the
    //           latest message by RFP_ProductEnquiryProcessor and was created
    //           BEFORE this email, so it is excluded).
    // Duplicate guard: RFP_Processing_Event__c (Notification,
    // 'LEADNOTIF-<email message Id>') plus a per-transaction set.
    // ------------------------------------------------------------------

    private static final String TITLE_NEW_LEAD =
        '🔔 New Lead Created \u2013 RFP Received';
    private static final String TITLE_EXISTING_LEAD =
        '🔔 Existing Lead \u2013 New Products Requested';

    private static Set<String> consolidatedSentInTransaction =
        new Set<String>();
    @TestVisible private static List<String> consolidatedTitles =
        new List<String>();
    @TestVisible private static List<String> consolidatedBodies =
        new List<String>();

    private static void sendConsolidatedLeadNotifications(
        List<MatchingInput> inputs,
        Map<Id, RFP_Request__c> requestMap,
        Set<Id> newLeadRequestIds,
        Set<Id> followUpRequestIds
    ) {

        if (inputs == null || inputs.isEmpty()) {
            return;
        }

        // 1. Requests on the Lead path, with the email message processed now.

        Map<Id, Id> messageByRequest = new Map<Id, Id>();
        Set<Id> candidateIds = new Set<Id>();

        for (MatchingInput input : inputs) {

            if (input == null || input.rfpRequestId == null) {
                continue;
            }

            RFP_Request__c rfp = requestMap.get(input.rfpRequestId);

            if (rfp == null ||
                rfp.Lead__c == null ||
                rfp.Contact__c != null ||
                rfp.Opportunity__c != null ||
                followUpRequestIds.contains(rfp.Id)) {
                continue;
            }

            candidateIds.add(rfp.Id);

            if (input.sourceMessageId != null) {
                messageByRequest.put(rfp.Id, input.sourceMessageId);
            }
        }

        if (candidateIds.isEmpty()) {
            return;
        }

        // 2. Skip what was already notified (repeated processing).

        Map<Id, String> corrByRequest = new Map<Id, String>();

        for (Id requestId : candidateIds) {
            Id keyId = messageByRequest.containsKey(requestId)
                ? messageByRequest.get(requestId)
                : requestId;
            corrByRequest.put(requestId, 'LEADNOTIF-' + String.valueOf(keyId));
        }

        Set<String> alreadyHandled = new Set<String>();

        for (RFP_Processing_Event__c existing : [
            SELECT Correlation_Id__c
            FROM RFP_Processing_Event__c
            WHERE Correlation_Id__c IN :corrByRequest.values()
            AND Stage__c = 'Notification'
            AND Status__c IN ('Success', 'Skipped')
        ]) {
            alreadyHandled.add(existing.Correlation_Id__c);
        }

        Set<Id> pendingIds = new Set<Id>();
        Set<Id> leadIds = new Set<Id>();
        Set<Id> messageIds = new Set<Id>();

        for (Id requestId : candidateIds) {

            String corrId = corrByRequest.get(requestId);

            if (alreadyHandled.contains(corrId) ||
                consolidatedSentInTransaction.contains(corrId)) {
                continue;
            }

            pendingIds.add(requestId);
            leadIds.add(requestMap.get(requestId).Lead__c);

            if (messageByRequest.containsKey(requestId)) {
                messageIds.add(messageByRequest.get(requestId));
            }
        }

        if (pendingIds.isEmpty()) {
            return;
        }

        // 3. Lead, email message time and Product Enquiries (one query each).

        Map<Id, Lead> leads = new Map<Id, Lead>([
            SELECT Id, Name, IsConverted, OwnerId
            FROM Lead
            WHERE Id IN :leadIds
        ]);

        Map<Id, Datetime> messageCreated = new Map<Id, Datetime>();

        if (!messageIds.isEmpty()) {
            for (RFP_Email_Message__c msg : [
                SELECT Id, CreatedDate
                FROM RFP_Email_Message__c
                WHERE Id IN :messageIds
            ]) {
                messageCreated.put(msg.Id, msg.CreatedDate);
            }
        }

        Map<Id, List<Product_Enquiry__c>> enquiriesByRequest =
            new Map<Id, List<Product_Enquiry__c>>();

        for (Product_Enquiry__c pe : [
            SELECT Id, RFP_Request__c, Source_Message__c,
                   Product_Name_Raw__c, Strength__c,
                   Quantity__c, Unit_Raw__c, Unit__c,
                   Match_Status__c, Product__c, Product__r.Name,
                   CreatedDate
            FROM Product_Enquiry__c
            WHERE RFP_Request__c IN :pendingIds
            AND Merged_Into__c = null
            ORDER BY CreatedDate ASC, Id ASC
        ]) {

            if (!enquiriesByRequest.containsKey(pe.RFP_Request__c)) {
                enquiriesByRequest.put(
                    pe.RFP_Request__c,
                    new List<Product_Enquiry__c>()
                );
            }

            enquiriesByRequest.get(pe.RFP_Request__c).add(pe);
        }

        // 4. Build one notification per request.

        List<CustomNotificationType> notificationTypes = [
            SELECT Id
            FROM CustomNotificationType
            WHERE DeveloperName = 'RFP_Lead_Created'
            LIMIT 1
        ];

        if (notificationTypes.isEmpty() && !Test.isRunningTest()) {
            System.debug('RFP Lead notification type not found.');
            return;
        }

        Map<Id, Id> ownerByLead = new Map<Id, Id>();

        for (Lead l : leads.values()) {
            ownerByLead.put(l.Id, l.OwnerId);
        }

        Map<Id, Set<String>> recipients =
            RFP_NotificationRecipients.resolve(ownerByLead);

        List<RFP_Processing_Event__c> events =
            new List<RFP_Processing_Event__c>();

        for (Id requestId : pendingIds) {

            RFP_Request__c rfp = requestMap.get(requestId);
            Lead lead = leads.get(rfp.Lead__c);

            if (lead == null) {
                continue;
            }

            Boolean isNewLead = newLeadRequestIds.contains(requestId);

            // Case 2 applies to an unconverted Lead only.
            if (!isNewLead && lead.IsConverted) {
                continue;
            }

            Id messageId = messageByRequest.get(requestId);
            Datetime messageTime = messageCreated.get(messageId);

            List<String> matched = new List<String>();
            List<String> unmatched = new List<String>();

            List<Product_Enquiry__c> enquiries =
                enquiriesByRequest.get(requestId);

            if (enquiries != null) {

                for (Product_Enquiry__c pe : enquiries) {

                    // Only the email being processed.
                    if (messageId != null &&
                        pe.Source_Message__c != messageId) {
                        continue;
                    }

                    // Existing Lead: only requirements that are new in this
                    // email (earlier requirements were created before it).
                    if (!isNewLead &&
                        messageTime != null &&
                        pe.CreatedDate < messageTime) {
                        continue;
                    }

                    if (pe.Match_Status__c == 'Matched' &&
                        pe.Product__c != null) {

                        matched.add(RFP_NotificationFormat.product(
                            String.isBlank(pe.Product__r.Name)
                                ? pe.Product_Name_Raw__c
                                : pe.Product__r.Name,
                            pe.Strength__c,
                            pe.Quantity__c,
                            String.isBlank(pe.Unit_Raw__c)
                                ? pe.Unit__c : pe.Unit_Raw__c
                        ));

                    } else {

                        unmatched.add(RFP_NotificationFormat.product(
                            pe.Product_Name_Raw__c,
                            pe.Strength__c,
                            pe.Quantity__c,
                            String.isBlank(pe.Unit_Raw__c)
                                ? pe.Unit__c : pe.Unit_Raw__c
                        ));
                    }
                }
            }

            // Each product once, with its strength, quantity and unit.
            List<RFP_NotificationFormat.Section> sections =
                new List<RFP_NotificationFormat.Section>{
                    new RFP_NotificationFormat.Section(
                        RFP_NotificationFormat.MATCHED +
                            (isNewLead ? ' Matched Products' : ' Newly Matched'),
                        matched, true),
                    new RFP_NotificationFormat.Section(
                        RFP_NotificationFormat.UNMATCHED +
                            (isNewLead ? ' Unmatched Products' : ' Newly Unmatched'),
                        unmatched, true)
                };

            matched = sections[0].items;
            unmatched = sections[1].items;

            Integer total = matched.size() + unmatched.size();

            // Existing Lead and nothing new: no notification.
            if (!isNewLead && total == 0) {
                continue;
            }

            // Too long: whole products are left out and counted ("+ N more").
            String body = RFP_NotificationFormat.compose(
                new List<String>{
                    (isNewLead ? 'New Lead: ' : 'Existing Lead: ') + lead.Name,
                    'RFP Request: ' + rfp.Name,
                    '',
                    isNewLead
                        ? RFP_NotificationFormat.REQUESTED +
                            ' Total Products Requested: ' + total
                        : RFP_NotificationFormat.NEWLY_ADDED +
                            ' Newly Added Products: ' + total
                },
                sections,
                null,
                'Open ' + rfp.Name + ' for the complete list.'
            );

            Boolean truncated = RFP_NotificationFormat.isShortened(sections);

            String title = isNewLead ? TITLE_NEW_LEAD : TITLE_EXISTING_LEAD;

            Set<String> userIds = new Set<String>();

            if (recipients.containsKey(lead.Id)) {
                for (String userId : recipients.get(lead.Id)) {
                    // Custom notifications go to Users only.
                    if (userId != null && userId.startsWith('005')) {
                        userIds.add(userId);
                    }
                }
            }

            String corrId = corrByRequest.get(requestId);

            consolidatedTitles.add(title);
            consolidatedBodies.add(body);

            if (userIds.isEmpty() || notificationTypes.isEmpty()) {
                continue;
            }

            try {

                Messaging.CustomNotification notification =
                    new Messaging.CustomNotification();

                notification.setNotificationTypeId(notificationTypes[0].Id);
                notification.setTitle(title);
                notification.setBody(body);

                // The Lead normally; the RFP Request (full details) when the
                // product list had to be shortened.
                notification.setTargetId(truncated ? rfp.Id : lead.Id);

                notification.send(userIds);

                consolidatedSentInTransaction.add(corrId);

                events.add(new RFP_Processing_Event__c(
                    Correlation_Id__c = corrId,
                    Stage__c = 'Notification',
                    Status__c = 'Success',
                    Related_Record_Id__c = String.valueOf(rfp.Id),
                    Message__c = (isNewLead ? 'New Lead' : 'Existing Lead') +
                        ' notification sent: ' + total + ' product(s), ' +
                        matched.size() + ' matched, ' +
                        unmatched.size() + ' unmatched.',
                    Started_At__c = System.now(),
                    Attempt__c = 1
                ));

            } catch (Exception e) {

                System.debug(
                    'RFP consolidated Lead notification failed: ' +
                    e.getMessage()
                );
                RFP_EmailProcessingQueueable.logFailure(
                    'Notification',
                    lead.Id,
                    'Lead notification failed: ' + e.getMessage()
                );
            }
        }

        if (!events.isEmpty()) {
            Database.insert(events, false);
        }
    }

    // ------------------------------------------------------------------
    // Customer acknowledgement after a Lead is created from an RFP Request.
    // Sent once per RFP Request (Rule 4 Leads only); never throws.
    // Duplicate guard: RFP_Request__c.Ack_Sent_At__c and an
    // RFP_Processing_Event__c (Notification, 'LEADACK-<RFP Request Id>').
    // ------------------------------------------------------------------

    @TestVisible private static Integer leadNotificationsSent = 0;
    @TestVisible private static List<String> leadNotificationBodies =
        new List<String>();
    @TestVisible private static Set<String> leadAckSentInTransaction =
        new Set<String>();
    @TestVisible private static List<String> leadAckSubjects =
        new List<String>();

    // Used in tests: the customer Message-ID each acknowledgement replies to.
    @TestVisible private static List<String> leadAckReplyTo =
        new List<String>();

    // Also used by RFP_RepeatOrderLeadService.
    public static void sendLeadAcknowledgements(Set<Id> rfpRequestIds) {

        if (rfpRequestIds == null || rfpRequestIds.isEmpty()) {
            return;
        }

        try {

            Set<String> correlationIds = new Set<String>();

            for (Id rid : rfpRequestIds) {
                correlationIds.add('LEADACK-' + String.valueOf(rid));
            }

            Set<String> alreadyHandled = new Set<String>();

            for (RFP_Processing_Event__c ev : [
                SELECT Correlation_Id__c
                FROM RFP_Processing_Event__c
                WHERE Correlation_Id__c IN :correlationIds
                AND Stage__c = 'Notification'
                AND Status__c IN ('Success', 'Skipped')
            ]) {
                alreadyHandled.add(ev.Correlation_Id__c);
            }

            List<RFP_Request__c> ackRequests = [
                SELECT Id, Name, Requester_Email__c,
                       Requester_First_Name__c, Requester_Last_Name__c,
                       Ack_Sent_At__c, Lead__c,
                       Lead__r.FirstName, Lead__r.LastName, Lead__r.Email,
                       Email_Thread__c,
                       Email_Thread__r.Requester_Email__c
                FROM RFP_Request__c
                WHERE Id IN :rfpRequestIds
            ];

            // The customer's latest email per thread. The acknowledgement is
            // sent as a reply to it, so an answer returns to the same thread.
            Set<Id> threadIds = new Set<Id>();
            for (RFP_Request__c rfp : ackRequests) {
                if (rfp.Email_Thread__c != null) {
                    threadIds.add(rfp.Email_Thread__c);
                }
            }
            Map<Id, String> messageIdByThread = new Map<Id, String>();
            if (!threadIds.isEmpty()) {
                for (RFP_Email_Message__c message : [
                    SELECT Email_Thread__c, Message_Id__c
                    FROM RFP_Email_Message__c
                    WHERE Email_Thread__c IN :threadIds
                    AND Message_Id__c != null
                    ORDER BY CreatedDate ASC, Id ASC
                ]) {
                    messageIdByThread.put(
                        message.Email_Thread__c,
                        message.Message_Id__c
                    );
                }
            }

            Set<String> ownMailboxes = new Set<String>();
            Id orgWideId = null;

            for (OrgWideEmailAddress owa : [
                SELECT Id, Address FROM OrgWideEmailAddress
                ORDER BY CreatedDate ASC
            ]) {
                if (orgWideId == null) {
                    orgWideId = owa.Id;
                }
                if (!String.isBlank(owa.Address)) {
                    ownMailboxes.add(owa.Address.toLowerCase());
                }
            }

            Pattern emailPattern = Pattern.compile(
                '^[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$'
            );

            List<Messaging.SingleEmailMessage> ackEmails =
                new List<Messaging.SingleEmailMessage>();
            List<RFP_Request__c> ackSentRequests =
                new List<RFP_Request__c>();
            List<RFP_Processing_Event__c> ackEvents =
                new List<RFP_Processing_Event__c>();

            for (RFP_Request__c rfp : ackRequests) {

                String corrId = 'LEADACK-' + String.valueOf(rfp.Id);

                if (rfp.Ack_Sent_At__c != null ||
                    rfp.Lead__c == null ||
                    alreadyHandled.contains(corrId) ||
                    leadAckSentInTransaction.contains(corrId)) {
                    continue;
                }

                String toAddress = rfp.Requester_Email__c;

                if (String.isBlank(toAddress) &&
                    rfp.Email_Thread__r != null) {
                    toAddress = rfp.Email_Thread__r.Requester_Email__c;
                }

                if (String.isBlank(toAddress)) {
                    toAddress = rfp.Lead__r.Email;
                }

                if (String.isBlank(toAddress) ||
                    !emailPattern.matcher(toAddress.trim()).matches()) {

                    ackEvents.add(buildLeadAckEvent(corrId, rfp.Id,
                        'Skipped',
                        'Lead acknowledgement not sent: customer email missing or invalid.'));
                    continue;
                }

                toAddress = toAddress.trim();

                // Never mail our own mailboxes (avoids a mail loop).
                if (ownMailboxes.contains(toAddress.toLowerCase())) {

                    ackEvents.add(buildLeadAckEvent(corrId, rfp.Id,
                        'Skipped',
                        'Lead acknowledgement not sent: recipient is an RFP mailbox.'));
                    continue;
                }

                // Customer name: request first/last name, else Lead name.
                List<String> nameParts = new List<String>();

                if (!String.isBlank(rfp.Requester_First_Name__c)) {
                    nameParts.add(rfp.Requester_First_Name__c.trim());
                }
                if (!String.isBlank(rfp.Requester_Last_Name__c)) {
                    nameParts.add(rfp.Requester_Last_Name__c.trim());
                }
                if (nameParts.isEmpty() && rfp.Lead__r != null) {
                    if (!String.isBlank(rfp.Lead__r.FirstName)) {
                        nameParts.add(rfp.Lead__r.FirstName.trim());
                    }
                    if (!String.isBlank(rfp.Lead__r.LastName)) {
                        nameParts.add(rfp.Lead__r.LastName.trim());
                    }
                }

                String customerName = nameParts.isEmpty()
                    ? 'Customer' : String.join(nameParts, ' ');

                String subject =
                    'Acknowledgement of Your Request \u2013 ' + rfp.Name;

                Messaging.SingleEmailMessage email =
                    new Messaging.SingleEmailMessage();

                email.setToAddresses(new List<String>{ toAddress });

                if (orgWideId != null) {
                    email.setOrgWideEmailAddressId(orgWideId);
                }

                email.setSubject(subject);

                String customerMessageId =
                    messageIdByThread.get(rfp.Email_Thread__c);
                if (customerMessageId != null) {
                    email.setInReplyTo(customerMessageId);
                    email.setReferences(customerMessageId);
                    leadAckReplyTo.add(customerMessageId);
                }
                email.setPlainTextBody(
                    'Dear ' + customerName + ',\n\n' +
                    'Thank you for submitting your request. ' +
                    'We have successfully received and registered your request.\n\n' +
                    'Our team is reviewing your requirements and will contact ' +
                    'you shortly with further details.\n\n' +
                    'Best regards,\n' +
                    'Sales Team'
                );
                email.setSaveAsActivity(false);

                ackEmails.add(email);
                ackSentRequests.add(rfp);
                leadAckSentInTransaction.add(corrId);
                leadAckSubjects.add(subject);

                ackEvents.add(buildLeadAckEvent(corrId, rfp.Id, 'Success',
                    'Lead acknowledgement email sent to ' + toAddress + '.'));
            }

            if (!ackEmails.isEmpty()) {

                List<Messaging.SendEmailResult> results =
                    Messaging.sendEmail(ackEmails, false);

                List<RFP_Request__c> toStamp = new List<RFP_Request__c>();
                Integer idx = 0;

                for (RFP_Processing_Event__c ev : ackEvents) {

                    if (ev.Status__c != 'Success') {
                        continue;
                    }

                    if (results[idx].isSuccess()) {

                        toStamp.add(new RFP_Request__c(
                            Id = ackSentRequests[idx].Id,
                            Ack_Sent_At__c = System.now()
                        ));

                    } else {

                        ev.Status__c = 'Failed';
                        ev.Message__c = 'Lead acknowledgement failed: ' +
                            results[idx].getErrors()[0].getMessage();
                        leadAckSentInTransaction.remove(ev.Correlation_Id__c);
                    }

                    idx++;
                }

                if (!toStamp.isEmpty()) {
                    Database.update(toStamp, false);
                }
            }

            if (!ackEvents.isEmpty()) {
                Database.insert(ackEvents, false);
            }

        } catch (Exception e) {

            System.debug(
                'RFP Lead acknowledgement failed: ' + e.getMessage()
            );
            for (Id rid : rfpRequestIds) {
                RFP_EmailProcessingQueueable.logFailure(
                    'Notification',
                    rid,
                    'Lead acknowledgement failed: ' + e.getMessage()
                );
            }
        }
    }

    private static RFP_Processing_Event__c buildLeadAckEvent(
        String corrId,
        Id requestId,
        String status,
        String message
    ) {

        return new RFP_Processing_Event__c(
            Correlation_Id__c = corrId,
            Stage__c = 'Notification',
            Status__c = status,
            Related_Record_Id__c = String.valueOf(requestId),
            Message__c = message,
            Started_At__c = System.now(),
            Attempt__c = 1
        );
    }

    // Derive Lead Company from email domain.

    public static String getLeadCompany(String email) {

        if (String.isBlank(email) || !email.contains('@')) {
            return 'Individual';
        }

        String domain = email.substringAfter('@')
            .trim()
            .toLowerCase();

        Set<String> publicDomains = new Set<String>{
            'gmail.com',
            'googlemail.com',
            'yahoo.com',
            'yahoo.co.in',
            'yahoo.co.uk',
            'outlook.com',
            'hotmail.com',
            'hotmail.co.in',
            'live.com',
            'msn.com',
            'icloud.com',
            'me.com',
            'mac.com',
            'aol.com',
            'protonmail.com',
            'proton.me',
            'gmx.com',
            'mail.com',
            'rediffmail.com'
        };

        if (publicDomains.contains(domain)) {
            return 'Individual';
        }

        List<String> parts = domain.split('\\.');

        if (parts.size() < 2) {
            return 'Individual';
        }

        Integer companyIndex = parts.size() - 2;

        Set<String> commonSecondLevelDomains = new Set<String>{
            'co', 'com', 'org', 'net', 'gov', 'edu'
        };

        if (parts.size() >= 3 &&
            commonSecondLevelDomains.contains(
                parts[parts.size() - 2]
            )) {

            companyIndex = parts.size() - 3;
        }

        String company = parts[companyIndex];

        if (String.isBlank(company)) {
            return 'Individual';
        }

        return company.substring(0, 1).toUpperCase() +
            company.substring(1);
    }
}