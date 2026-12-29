trigger RFP_ProductGapTrigger on Product_Gap__c (after update) {
    RFP_ProductEnquiryTriggerHandler.handleGapResolved(
        Trigger.new,
        Trigger.oldMap
    );
}