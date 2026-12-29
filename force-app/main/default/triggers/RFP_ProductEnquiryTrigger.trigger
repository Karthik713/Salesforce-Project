trigger RFP_ProductEnquiryTrigger on Product_Enquiry__c (
    before insert,
    before update,
    after update
) {

    // Automatically populate RFP Request lookup
    if (Trigger.isBefore &&
        (Trigger.isInsert || Trigger.isUpdate)) {

        RFP_ProductEnquiryTriggerHandler.populateRFPRequest(
            Trigger.new,
            Trigger.oldMap
        );
    }

    // Existing Opportunity Product creation
    // and customer acknowledgement functionality
    if (Trigger.isAfter && Trigger.isUpdate) {

        RFP_ProductEnquiryTriggerHandler.handleAfterUpdate(
            Trigger.new,
            Trigger.oldMap
        );
    }
}