public class RFP_EmailEventHandler {

    public static void handle(List<RFP_Email_Received__e> events) {

        Set<Id> emailMessageIds = new Set<Id>();

        for (RFP_Email_Received__e eventRecord : events) {

            String messageId = eventRecord.Email_Message_Id__c;

            if (String.isBlank(messageId)) {
                continue;
            }

            try {
                emailMessageIds.add(Id.valueOf(messageId));
            } catch (Exception ex) {
                System.debug('Invalid Email Message Id: ' + messageId);
            }
        }

        if (emailMessageIds.isEmpty()) {
            return;
        }

        // One job per thread, so replies are processed in order. Messages that
        // were already processed are skipped (repeated platform events).
        Map<Id, List<Id>> idsByThread = new Map<Id, List<Id>>();

        for (RFP_Email_Message__c message : [
            SELECT Id, Email_Thread__c
            FROM RFP_Email_Message__c
            WHERE Id IN :emailMessageIds
            AND Processing_Status__c = 'New'
            ORDER BY CreatedDate ASC, Id ASC
        ]) {
            Id key = message.Email_Thread__c == null
                ? message.Id
                : message.Email_Thread__c;

            if (!idsByThread.containsKey(key)) {
                idsByThread.put(key, new List<Id>());
            }
            idsByThread.get(key).add(message.Id);
        }

        // Anything above the job limit is handled by one last job, which works
        // through its messages one at a time.
        List<Id> overflow = new List<Id>();
        Integer freeJobs =
            Limits.getLimitQueueableJobs() - Limits.getQueueableJobs();

        for (List<Id> ids : idsByThread.values()) {
            if (freeJobs > 1) {
                System.enqueueJob(new RFP_EmailProcessingQueueable(ids));
                freeJobs--;
            } else {
                overflow.addAll(ids);
            }
        }

        if (!overflow.isEmpty()) {
            System.enqueueJob(new RFP_EmailProcessingQueueable(overflow));
        }
    }
}