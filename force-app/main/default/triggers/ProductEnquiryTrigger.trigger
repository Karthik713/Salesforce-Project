trigger ProductEnquiryTrigger on Product_Enquiry__c (after insert, after update) {
    if (Trigger.isAfter && Trigger.isInsert) {
        ProductEnquiryTriggerHandler.handleAfterInsert(Trigger.new);
    }
    if (Trigger.isAfter && Trigger.isUpdate) {
        ProductEnquiryTriggerHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
    }
}