trigger RFP_LeadConversionTrigger on Lead (
    before update,
    after update
) {

    if (Trigger.isBefore && Trigger.isUpdate) {

        RFP_LeadConversionHandler.validateConversion(
            Trigger.new,
            Trigger.oldMap
        );
    }

    if (Trigger.isAfter && Trigger.isUpdate) {

        List<Lead> convertedLeads = new List<Lead>();

        // 23-Dec-2026: every converted Lead, with or without an Opportunity.
        List<Lead> allConvertedLeads = new List<Lead>();

        for (Lead currentLead : Trigger.new) {

            Lead oldLead = Trigger.oldMap.get(
                currentLead.Id
            );

            if (!oldLead.IsConverted &&
                currentLead.IsConverted) {

                allConvertedLeads.add(currentLead);
            }

            if (!oldLead.IsConverted &&
                currentLead.IsConverted &&
                currentLead.ConvertedOpportunityId != null) {

                convertedLeads.add(currentLead);
            }
        }

        if (!convertedLeads.isEmpty()) {

            RFP_OpportunityProductHandler.createOpportunityProducts(convertedLeads);

            // 21-Dec-2026: an RFP Lead converted for a customer that already
            // exists is attached to the existing Account and Contact.
            RFP_ConvertedLeadAttachJob.enqueue(convertedLeads);
        }

        // 23-Dec-2026: details the standard Lead field mapping cannot
        // transfer (company phone, shipping address, Opportunity name,
        // description and RFP Request). Fills blank fields only and never
        // blocks a conversion.
        if (!allConvertedLeads.isEmpty()) {

            RFP_FieldMappingService.handleConvertedLeads(allConvertedLeads);
        }
    }
}