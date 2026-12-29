trigger OpportunityProductNotifyTrigger on OpportunityLineItem (after insert) {
    OpportunityProductNotifier.handleInsert(Trigger.new);
}