/**
 * Round Robin ownership of new RFP Leads.
 *
 * Members, order and availability are RFP_Assignment_Member__c records; the
 * position is kept in one RFP_Assignment_Tracker__c record. No code change is
 * needed to add, remove or pause a member.
 *
 * Only RFP_CustomerMatchingService calls this, and only for a customer without
 * a Lead, Contact or Opportunity. Repeat orders and manual Leads never do.
 *
 * Without sharing: the result must not depend on who runs the email job.
 */
public without sharing class RFP_LeadAssignmentService {

    public static final String TRACKER_KEY = 'RFP_LEAD';
    private static final Integer LOCK_ATTEMPTS = 2;

    /**
     * Sets the owners and inserts the Leads, all or none. The tracker moves only
     * after the insert succeeds; any exception rolls back the caller's
     * transaction, so the email is retried from the same position.
     *
     * When nobody can be assigned, each Lead keeps the owner it came with and
     * the problem is written to the processing log.
     */
    public static void insertLeads(List<Lead> leads) {

        if (leads.isEmpty()) {
            return;
        }

        // Held until the transaction ends: concurrent emails wait here, so
        // everything below is read after the previous email has finished.
        RFP_Assignment_Tracker__c tracker = lockTracker();

        List<RFP_Assignment_Member__c> members = [
            SELECT Id, User__c, User__r.IsActive, Sequence_Number__c, Active__c,
                   Available__c, Is_Fallback__c, Total_Assigned_Leads__c
            FROM RFP_Assignment_Member__c
            WHERE User__c != null
            ORDER BY Sequence_Number__c ASC
        ];
        Set<Id> possibleOwners = getPossibleOwners(members);

        List<RFP_Assignment_Member__c> rotation =
            new List<RFP_Assignment_Member__c>();
        RFP_Assignment_Member__c fallback;

        for (RFP_Assignment_Member__c member : members) {
            if (!possibleOwners.contains(member.User__c)) {
                continue;
            }
            if (member.Active__c && member.Available__c) {
                rotation.add(member);
            }
            if (member.Is_Fallback__c) {
                fallback = member;
            }
        }

        if (rotation.isEmpty() && fallback == null) {
            insert leads;
            RFP_EmailProcessingQueueable.logFailure('Lead Creation', leads[0].Id,
                'Round Robin: no eligible member and no eligible fallback. '
                + leads.size() + ' Lead(s) kept the RFP Request owner. '
                + 'Check the RFP Assignment Members.');
            return;
        }

        Integer next = firstAfter(rotation, tracker.Last_Assigned_Sequence__c);
        Datetime now = System.now();
        Map<Id, SObject> changes = new Map<Id, SObject>();

        for (Lead newLead : leads) {

            RFP_Assignment_Member__c member = fallback;

            if (!rotation.isEmpty()) {
                member = rotation[next];
                next = Math.mod(next + 1, rotation.size());
                // The fallback does not move the rotation.
                tracker.Last_Assigned_Sequence__c = member.Sequence_Number__c;
            }

            newLead.OwnerId = member.User__c;
            member.Total_Assigned_Leads__c =
                (member.Total_Assigned_Leads__c == null
                    ? 0 : member.Total_Assigned_Leads__c) + 1;
            member.Last_Assigned_At__c = now;
            tracker.Last_Assigned_User__c = member.User__c;
            tracker.Last_Assigned_At__c = now;

            // Only the counters, so an administrator's edit is not overwritten.
            changes.put(member.Id, new RFP_Assignment_Member__c(
                Id = member.Id,
                Total_Assigned_Leads__c = member.Total_Assigned_Leads__c,
                Last_Assigned_At__c = now
            ));
        }

        insert leads;

        changes.put(tracker.Id, tracker);
        update changes.values();
    }

    // Index of the first member after the last used sequence number, or 0.
    private static Integer firstAfter(
        List<RFP_Assignment_Member__c> rotation, Decimal lastSequence
    ) {
        for (Integer i = 0; i < rotation.size(); i++) {
            if (lastSequence == null ||
                rotation[i].Sequence_Number__c > lastSequence) {
                return i;
            }
        }
        return 0;
    }

    // Active users who can read Leads; Salesforce rejects any other owner.
    private static Set<Id> getPossibleOwners(
        List<RFP_Assignment_Member__c> members
    ) {
        Set<Id> activeIds = new Set<Id>();
        for (RFP_Assignment_Member__c member : members) {
            if (member.User__r.IsActive) {
                activeIds.add(member.User__c);
            }
        }

        Set<Id> possible = new Set<Id>();
        if (!activeIds.isEmpty()) {
            for (PermissionSetAssignment access : [
                SELECT AssigneeId
                FROM PermissionSetAssignment
                WHERE AssigneeId IN :activeIds
                AND PermissionSetId IN (
                    SELECT ParentId FROM ObjectPermissions
                    WHERE SobjectType = 'Lead' AND PermissionsRead = true
                )
            ]) {
                possible.add(access.AssigneeId);
            }
        }
        return possible;
    }

    private static RFP_Assignment_Tracker__c lockTracker() {

        for (Integer attempt = 1; ; attempt++) {
            try {
                List<RFP_Assignment_Tracker__c> trackers = [
                    SELECT Id, Last_Assigned_Sequence__c
                    FROM RFP_Assignment_Tracker__c
                    WHERE Assignment_Key__c = :TRACKER_KEY
                    FOR UPDATE
                ];
                if (!trackers.isEmpty()) {
                    return trackers[0];
                }
                // The unique key keeps this to one record even when two emails
                // arrive together; the loser reads the winner's record.
                Database.insert(new RFP_Assignment_Tracker__c(
                    Name = 'RFP Lead Assignment',
                    Assignment_Key__c = TRACKER_KEY,
                    Last_Assigned_Sequence__c = 0
                ), false);
                if (attempt > LOCK_ATTEMPTS) {
                    throw new AssignmentException(
                        'The RFP Assignment Tracker could not be created.');
                }
            } catch (QueryException e) {
                // Salesforce already waited about 10 seconds for the lock. After
                // the last attempt the email job's own retry takes over.
                if (attempt >= LOCK_ATTEMPTS) {
                    throw e;
                }
            }
        }
        return null;
    }

    public class AssignmentException extends Exception {}
}