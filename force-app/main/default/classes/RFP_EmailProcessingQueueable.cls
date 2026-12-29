/**
 * Processes captured emails: pre-check, then the AI extraction flow.
 *
 * One email per transaction, so a failure never rolls back another email and
 * no AI callout follows uncommitted database work. A Finalizer retries a
 * failed email and, after MAX_ATTEMPTS, marks it 'Error' and logs it.
 */
public class RFP_EmailProcessingQueueable
    implements Queueable, Database.AllowsCallouts {

    /** Replaces the AI extraction flow in tests. */
    public interface Extractor {
        void extract(Id messageId);
    }

    @TestVisible private static final Integer MAX_ATTEMPTS = 3;
    private static final Integer RETRY_DELAY_MINUTES = 1;

    @TestVisible private static Extractor testExtractor;

    // Messages of one email thread, oldest first.
    private List<Id> messageIds;

    public RFP_EmailProcessingQueueable(List<Id> messageIds) {
        this.messageIds = messageIds;
    }

    public void execute(QueueableContext context) {

        if (messageIds == null || messageIds.isEmpty()) {
            return;
        }

        if (context != null) {
            System.attachFinalizer(new Recovery(messageIds));
        }

        // The pre-check only writes when it ignores a message, and an ignored
        // message is not extracted, so the AI callout stays allowed.
        Set<Id> eligibleIds = RFP_Pipeline.execute(
            new Set<Id>{ messageIds[0] },
            new List<RFP_IStage>{ new RFP_PreCheckStage() }
        );

        if (!eligibleIds.isEmpty()) {
            extract(messageIds[0]);
        }
    }

    private static void extract(Id messageId) {

        if (testExtractor != null) {
            testExtractor.extract(messageId);
            return;
        }

        // Prompt Builder cannot be called from Apex tests.
        if (Test.isRunningTest()) {
            return;
        }

        Flow.Interview.createInterview(
            'RFP_Email_Extraction_Flow',
            new Map<String, Object>{ 'recordId' => String.valueOf(messageId) }
        ).start();
    }

    private class Recovery implements Finalizer {

        private List<Id> ids;

        Recovery(List<Id> ids) {
            this.ids = ids;
        }

        public void execute(FinalizerContext context) {
            if (context.getResult() == ParentJobResult.SUCCESS) {
                publishRemaining(ids);
                return;
            }
            Exception error = context.getException();
            recordFailure(
                ids,
                error == null
                    ? 'Unknown processing error.'
                    : error.getTypeName() + ': ' + error.getMessage()
            );
        }
    }

    @TestVisible
    private static void recordFailure(List<Id> ids, String error) {

        List<RFP_Email_Message__c> messages = [
            SELECT Id, Retry_Count__c
            FROM RFP_Email_Message__c
            WHERE Id = :ids[0]
        ];

        if (messages.isEmpty()) {
            publishRemaining(ids);
            return;
        }

        RFP_Email_Message__c message = messages[0];
        Integer attempts = message.Retry_Count__c == null
            ? 1
            : message.Retry_Count__c.intValue() + 1;

        message.Retry_Count__c = attempts;
        message.Last_Error__c = error.left(32768);

        if (attempts >= MAX_ATTEMPTS) {
            message.Processing_Status__c = 'Error';
        }

        update message;

        if (attempts < MAX_ATTEMPTS) {
            System.enqueueJob(
                new RFP_EmailProcessingQueueable(ids),
                RETRY_DELAY_MINUTES
            );
            return;
        }

        logFailure('Classification', message.Id, error);
        publishRemaining(ids);
    }

    // Publishing an event (instead of chaining) restarts the job depth, which
    // is limited to 5 in trial and developer orgs.
    private static void publishRemaining(List<Id> ids) {

        List<RFP_Email_Received__e> events =
            new List<RFP_Email_Received__e>();

        for (Integer i = 1; i < ids.size(); i++) {
            events.add(new RFP_Email_Received__e(
                Email_Message_Id__c = ids[i],
                Correlation_Id__c = ids[i]
            ));
        }

        if (!events.isEmpty()) {
            EventBus.publish(events);
        }
    }

    /** Writes a failure to the processing log. Never throws. */
    public static void logFailure(String stage, Id recordId, String error) {

        Database.insert(
            new RFP_Processing_Event__c(
                Correlation_Id__c = 'ERR-' + (recordId == null
                    ? 'CAPTURE'
                    : String.valueOf(recordId)),
                Stage__c = stage,
                Status__c = 'Failed',
                Related_Record_Id__c = recordId,
                Message__c = String.valueOf(error).left(32768),
                Started_At__c = System.now(),
                Attempt__c = 1
            ),
            false
        );
    }
}