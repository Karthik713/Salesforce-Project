/**
 * Decides who receives an RFP bell notification: the current record owner plus
 * the designated administrators. An administrator is an active member of the
 * Public Group RFP_Notification_Users whose profile has Modify All Data.
 * Other members of the group are NOT notified. No user is hardcoded: change
 * the group or the profile, not the code. Users in nested Public Groups count
 * too; roles in the group are not expanded. A user is never returned twice.
 *
 * Without sharing, so the result does not depend on who triggers the bell.
 * Never throws: on any problem the owner is still returned.
 */
public without sharing class RFP_NotificationRecipients {

    @TestVisible private static final String GROUP_NAME = 'RFP_Notification_Users';
    private static final Integer MAX_NESTING = 5;

    // Queries left for the rest of the transaction; below this, owners only.
    private static final Integer RESERVED_QUERIES = 25;

    private static List<User> members;

    // Used in tests: recipients by record.
    @TestVisible private static Map<Id, Set<String>> resolved =
        new Map<Id, Set<String>>();

    public class Request {
        @InvocableVariable(label='Record Id' required=true)
        public Id recordId;

        @InvocableVariable(label='Owner Id')
        public Id ownerId;
    }

    public class Result {
        @InvocableVariable(label='Recipient Ids')
        public List<String> recipientIds;
    }

    @InvocableMethod(
        label='Get RFP Notification Recipients'
        description='Record owner plus the administrators in RFP Notification Users'
    )
    public static List<Result> getRecipients(List<Request> requests) {

        Map<Id, Id> ownerByRecord = new Map<Id, Id>();
        for (Request request : requests) {
            ownerByRecord.put(request.recordId, request.ownerId);
        }

        Map<Id, Set<String>> recipients = resolve(ownerByRecord);

        List<Result> results = new List<Result>();
        for (Request request : requests) {
            Result result = new Result();
            result.recipientIds =
                new List<String>(recipients.get(request.recordId));
            results.add(result);
        }
        return results;
    }

    public static Map<Id, Set<String>> resolve(Map<Id, Id> ownerByRecord) {

        Map<Id, Set<String>> recipients = new Map<Id, Set<String>>();

        for (Id recordId : ownerByRecord.keySet()) {
            Set<String> userIds = new Set<String>();
            if (ownerByRecord.get(recordId) != null) {
                userIds.add(String.valueOf(ownerByRecord.get(recordId)));
            }
            recipients.put(recordId, userIds);
        }

        if (!recipients.isEmpty()) {
            try {
                addAdministrators(recipients);
            } catch (Exception e) {
                RFP_EmailProcessingQueueable.logFailure(
                    'Notification',
                    new List<Id>(recipients.keySet())[0],
                    'RFP notification administrators could not be added: ' + e.getMessage()
                );
            }
        }

        if (Test.isRunningTest()) {
            resolved.putAll(recipients);
        }
        return recipients;
    }

    // Modify All Data includes access to every record, so no access check
    // (and no query per record) is needed.
    private static void addAdministrators(Map<Id, Set<String>> recipients) {

        for (User administrator : getMembers()) {
            for (Set<String> userIds : recipients.values()) {
                userIds.add(String.valueOf(administrator.Id));
            }
        }
    }

    // Administrators in the group. Loaded once per transaction.
    private static List<User> getMembers() {

        if (members != null) {
            return members;
        }

        Set<Id> userIds = new Set<Id>();
        Set<Id> seenGroups = new Set<Id>();
        List<GroupMember> rows = [
            SELECT UserOrGroupId FROM GroupMember
            WHERE Group.DeveloperName = :GROUP_NAME AND Group.Type = 'Regular'
        ];

        for (Integer level = 0; level < MAX_NESTING && !rows.isEmpty(); level++) {
            Set<Id> nested = new Set<Id>();
            for (GroupMember row : rows) {
                if (row.UserOrGroupId.getSObjectType() == User.SObjectType) {
                    userIds.add(row.UserOrGroupId);
                } else if (seenGroups.add(row.UserOrGroupId)) {
                    nested.add(row.UserOrGroupId);
                }
            }
            rows = nested.isEmpty() || !hasQueriesLeft()
                ? new List<GroupMember>()
                : [SELECT UserOrGroupId FROM GroupMember WHERE GroupId IN :nested];
        }

        members = userIds.isEmpty()
            ? new List<User>()
            : [
                SELECT Id
                FROM User
                WHERE Id IN :userIds AND IsActive = true
                AND Profile.PermissionsModifyAllData = true
            ];
        return members;
    }

    private static Boolean hasQueriesLeft() {
        return Limits.getLimitQueries() - Limits.getQueries() > RESERVED_QUERIES;
    }
}