public class RFP_Pipeline {

    public static Set<Id> execute(
        Set<Id> emailMessageIds,
        List<RFP_IStage> stages
    ) {

        Set<Id> eligibleIds = new Set<Id>();

        if (emailMessageIds == null || emailMessageIds.isEmpty()) {
            return eligibleIds;
        }

        if (stages == null || stages.isEmpty()) {
            return eligibleIds;
        }

        // Execute the configured stages
        for (RFP_IStage stage : stages) {

            if (stage != null) {
                stage.execute(emailMessageIds);
            }
        }

        // Identify emails that passed Pre-Check
        for (RFP_Email_Message__c message : [
            SELECT Id
            FROM RFP_Email_Message__c
            WHERE Id IN :emailMessageIds
            AND Processing_Status__c = 'New'
        ]) {
            eligibleIds.add(message.Id);
        }

        return eligibleIds;
    }
}