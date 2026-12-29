public class RFP_LeadConversionHandler {

    public static void validateConversion(
        List<Lead> leads,
        Map<Id, Lead> oldMap
    ) {
        Set<Id> convertingLeadIds = new Set<Id>();

        for (Lead currentLead : leads) {

            Lead oldLead = oldMap.get(currentLead.Id);

            if (oldLead != null &&
                !oldLead.IsConverted &&
                currentLead.IsConverted) {

                convertingLeadIds.add(currentLead.Id);
            }
        }

        if (convertingLeadIds.isEmpty()) {
            return;
        }

        Map<Id, List<String>> errorsByLead =
            new Map<Id, List<String>>();

        for (Product_Enquiry__c pe : [
            SELECT Id,
                   Name,
                   Lead__c,
                   Match_Status__c,
                   Unmatched_Status__c
            FROM Product_Enquiry__c
            WHERE Lead__c IN :convertingLeadIds
        ]) {

            Boolean isMatched =
                pe.Match_Status__c == 'Matched';

            Boolean isUnmatchedStatusFilled =
                pe.Match_Status__c == 'Unmatched' &&
                String.isNotBlank(pe.Unmatched_Status__c);

            if (isMatched || isUnmatchedStatusFilled) {
                continue;
            }

            if (!errorsByLead.containsKey(pe.Lead__c)) {
                errorsByLead.put(
                    pe.Lead__c,
                    new List<String>()
                );
            }

            // Store only Product Enquiry names.
            errorsByLead.get(pe.Lead__c).add(pe.Name);
        }

        for (Lead currentLead : leads) {

            if (errorsByLead.containsKey(currentLead.Id)) {

                currentLead.addError(
                    'Lead Conversion Blocked\n\n' +
                    'Pending Product Enquiries: ' +
                    String.join(
                        errorsByLead.get(currentLead.Id),
                        ', '
                    ) +
                    '\n\n' +
                    'Action Required: Complete product matching ' +
                    'or select an Unmatched Status.\n\n' +
                    'Please resolve the above enquiries ' +
                    'and retry conversion.'
                );
            }
        }
    }
}