/**
 * Class Name : ProductEnquiryTriggerHandler  (trigger: ProductEnquiryTrigger)
 *
 * 18-Dec-2026: Task creation DISABLED (commented out, not deleted).
 *
 * Why: the record-triggered flow "Product Enquiry Unmatched" already creates the
 * "Review Unmatched Product Enquiry" Task and sends the bell notification to the
 * Lead Owner. This class created a second Task with WhoId = Lead AND
 * WhatId = Product Enquiry. Salesforce rejects that combination
 * (FIELD_INTEGRITY_EXCEPTION: cannot specify WhatId with a Lead WhoId), the
 * insert was not caught, and so the whole Product Enquiry insert failed whenever
 * a NEW unmatched Product Enquiry already had a Lead (every repeat enquiry after
 * the first email). The processor then rolled back, and the product was never
 * added to the Product Enquiries.
 *
 * The methods are kept so ProductEnquiryTrigger still compiles.
 */
public with sharing class ProductEnquiryTriggerHandler {

    public static void handleAfterInsert(List<Product_Enquiry__c> newList) {
        // Disabled: handled by the "Product Enquiry Unmatched" flow.
    }

    public static void handleAfterUpdate(List<Product_Enquiry__c> newList,
                                         Map<Id, Product_Enquiry__c> oldMap) {
        // Disabled: handled by the "Product Enquiry Unmatched" flow.
    }

    /* ORIGINAL LOGIC (DISABLED)

    private static final String UNMATCHED = 'Unmatched';

    public static void handleAfterInsert(List<Product_Enquiry__c> newList) {
        List<Product_Enquiry__c> toProcess = new List<Product_Enquiry__c>();
        for (Product_Enquiry__c pe : newList) {
            if (isUnmatched(pe)) {
                toProcess.add(pe);
            }
        }
        processUnmatched(toProcess);
    }

    public static void handleAfterUpdate(List<Product_Enquiry__c> newList,
                                         Map<Id, Product_Enquiry__c> oldMap) {
        List<Product_Enquiry__c> toProcess = new List<Product_Enquiry__c>();
        for (Product_Enquiry__c pe : newList) {
            Product_Enquiry__c oldPe = oldMap.get(pe.Id);
            if (isUnmatched(pe) && !isUnmatched(oldPe)) {
                toProcess.add(pe);
            }
        }
        processUnmatched(toProcess);
    }

    private static Boolean isUnmatched(Product_Enquiry__c pe) {
        return pe.Match_Status__c == UNMATCHED;
    }

    private static void processUnmatched(List<Product_Enquiry__c> enquiries) {
        if (enquiries.isEmpty()) return;

        Set<Id> leadIds = new Set<Id>();
        for (Product_Enquiry__c pe : enquiries) {
            if (pe.Lead__c != null) {
                leadIds.add(pe.Lead__c);
            }
        }

        Map<Id, Lead> leadMap = new Map<Id, Lead>(
            [SELECT Id, OwnerId, Name FROM Lead WHERE Id IN :leadIds]
        );

        List<Task> tasksToInsert = new List<Task>();
        for (Product_Enquiry__c pe : enquiries) {
            Lead ld = leadMap.get(pe.Lead__c);
            if (ld == null) continue;
            if (!String.valueOf(ld.OwnerId).startsWith('005')) continue;

            tasksToInsert.add(new Task(
                OwnerId      = ld.OwnerId,
                WhoId        = ld.Id,   // <-- Lead WhoId + WhatId is not allowed
                WhatId       = pe.Id,
                Subject      = 'Unmatched Product Enquiry - Follow up',
                Status       = 'Not Started',
                Priority     = 'Normal',
                ActivityDate = Date.today().addDays(1)
            ));
        }

        if (!tasksToInsert.isEmpty()) {
            insert tasksToInsert;
        }
    }
    */
}