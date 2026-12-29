public class RFP_PreCheckStage implements RFP_IStage {

    public void execute(Set<Id> emailMessageIds) {

        List<RFP_Email_Message__c> messages = [
            SELECT Id, Subject__c, From_Address__c,
                   Processing_Status__c
            FROM RFP_Email_Message__c
            WHERE Id IN :emailMessageIds
            AND Processing_Status__c = 'New'
        ];

        List<RFP_Email_Message__c> messagesToUpdate =
            new List<RFP_Email_Message__c>();

        for (RFP_Email_Message__c message : messages) {

            String subject = message.Subject__c == null
                ? ''
                : message.Subject__c.toLowerCase();

            String sender = message.From_Address__c == null
                ? ''
                : message.From_Address__c.toLowerCase();

            String ignoreReason;

            if (
                subject.contains('automatic reply') ||
                subject.contains('out of office') ||
                subject.contains('undeliverable') ||
                subject.contains('delivery status notification') ||
                sender.contains('mailer-daemon') ||
                sender.contains('postmaster')
            ) {
                ignoreReason = 'Automatic reply or delivery failure';
            }

            if (ignoreReason != null) {
                message.Processing_Status__c = 'Ignored';
                message.Ignore_Reason__c = ignoreReason;
                messagesToUpdate.add(message);
            }
        }

        if (!messagesToUpdate.isEmpty()) {
            update messagesToUpdate;
        }
    }
}