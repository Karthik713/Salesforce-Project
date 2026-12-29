/**
 * Fills the hidden unique keys, so Salesforce itself rejects a second record for
 * the same user and a second fallback. No queries and no DML.
 */
trigger RFP_AssignmentMemberTrigger on RFP_Assignment_Member__c (
    before insert, before update
) {
    for (RFP_Assignment_Member__c member : Trigger.new) {
        member.User_Key__c = member.User__c;
        member.Fallback_Key__c = member.Is_Fallback__c ? 'FALLBACK' : null;
    }
}