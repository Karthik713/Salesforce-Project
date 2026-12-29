trigger RFP_EmailEventSubscriber on RFP_Email_Received__e (after insert) {
	 RFP_EmailEventHandler.handle(Trigger.New);
}