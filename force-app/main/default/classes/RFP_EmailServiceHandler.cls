global class RFP_EmailServiceHandler implements Messaging.InboundEmailHandler {

    global Messaging.InboundEmailResult handleInboundEmail(
        Messaging.InboundEmail email,
        Messaging.InboundEnvelope envelope
    ) {
        Messaging.InboundEmailResult result =
            new Messaging.InboundEmailResult();

        result.success = true;

        Id capturedMessageId;

        try {
            // 1. Extract email headers
            String messageId = email.messageId;
            String inReplyTo = email.inReplyTo;

            List<String> references = email.references == null
                ? new List<String>()
                : email.references;

            // 2. Prevent duplicate email storage
            if (String.isNotBlank(messageId)) {
                List<RFP_Email_Message__c> existingMessages = [
                    SELECT Id
                    FROM RFP_Email_Message__c
                    WHERE Message_Id__c = :messageId
                    LIMIT 1
                ];

                if (!existingMessages.isEmpty()) {
                    return result;
                }
            }

            // 3. Identify mailbox from Exchange custom header
            String mailboxAddress;

            Boolean isAutoReply = false;

            if (email.headers != null) {
                for (Messaging.InboundEmail.Header h : email.headers) {
                    if (isAutoReplyHeader(h)) {
                        isAutoReply = true;
                    }
                }
                for (Messaging.InboundEmail.Header h : email.headers) {
                    if (h.name != null &&
                        h.name.equalsIgnoreCase('X-RFP-Mailbox')) {
                        mailboxAddress = h.value;
                        break;
                    }
                }
            }

            Id mailboxId;

            if (String.isNotBlank(mailboxAddress)) {
                List<RFP_Mailbox__c> mailboxes = [
                    SELECT Id
                    FROM RFP_Mailbox__c
                    WHERE Email_Address__c = :mailboxAddress
                    LIMIT 1
                ];

                if (!mailboxes.isEmpty()) {
                    mailboxId = mailboxes[0].Id;
                }
            }

            // 4. Normalize subject for thread matching
            String normalizedSubject = email.subject == null
                ? ''
                : email.subject.trim().toLowerCase();

            while (normalizedSubject.startsWith('re:') ||
                   normalizedSubject.startsWith('fw:') ||
                   normalizedSubject.startsWith('fwd:')) {

                if (normalizedSubject.startsWith('fwd:')) {
                    normalizedSubject =
                        normalizedSubject.substring(4).trim();
                } else {
                    normalizedSubject =
                        normalizedSubject.substring(3).trim();
                }
            }

            // 5. Find an existing thread using email references
            Id threadId;

            Set<String> parentMessageIds = new Set<String>();

            if (String.isNotBlank(inReplyTo)) {
                parentMessageIds.add(inReplyTo);
            }

            parentMessageIds.addAll(references);

            if (!parentMessageIds.isEmpty()) {
                List<RFP_Email_Message__c> parentMessages = [
                    SELECT Email_Thread__c
                    FROM RFP_Email_Message__c
                    WHERE Message_Id__c IN :parentMessageIds
                    AND Email_Thread__c != null
                    LIMIT 1
                ];

                if (!parentMessages.isEmpty()) {
                    threadId = parentMessages[0].Email_Thread__c;
                }
            }

            // 6. Create or find thread using fallback key
            if (threadId == null) {
                String threadInput =
                    normalizedSubject + '|' +
                    String.valueOf(email.fromAddress).toLowerCase();

                String threadHash = EncodingUtil.convertToHex(
                    Crypto.generateDigest(
                        'SHA-256',
                        Blob.valueOf(threadInput)
                    )
                );

                String threadKey = 'SUBJ:' + threadHash;

                List<RFP_Email_Thread__c> threads = [
                    SELECT Id
                    FROM RFP_Email_Thread__c
                    WHERE Thread_Key__c = :threadKey
                    LIMIT 1
                ];

                if (!threads.isEmpty()) {
                    threadId = threads[0].Id;
                } else {
                    RFP_Email_Thread__c newThread =
                        new RFP_Email_Thread__c();

                    newThread.Thread_Key__c = threadKey;
                    newThread.Normalized_Subject__c =
                        normalizedSubject;
                    newThread.Requester_Email__c =
                        email.fromAddress;
                    newThread.First_Message_At__c = System.now();
                    newThread.Last_Message_At__c = System.now();

                    insert newThread;
                    threadId = newThread.Id;
                }
            }

            // 7. Prepare email body
            // For a REPLY, keep only the newly written text and drop the
            // quoted earlier messages ("On ... wrote:", "> ...", Outlook
            // From/Sent header block). The earlier emails already exist as
            // their own RFP Email Message records, so only the new reply is
            // read by the extraction flow. Forwards and first emails are
            // kept in full.
            Boolean isReply = isReplyEmail(
                email.subject, inReplyTo, references
            );

            String bodyText = email.plainTextBody;

            if (String.isNotBlank(bodyText)) {
                if (isReply) {
                    bodyText = removeQuotedReply(bodyText);
                }
            } else {
                bodyText = email.htmlBody;

                if (isReply) {
                    bodyText = removeQuotedHtml(bodyText);
                }
            }

            // Body_Text__c is a 32,768 character field
            if (bodyText != null && bodyText.length() > 32768) {
                bodyText = bodyText.substring(0, 32768);
            }

            // 8. Count attachments received
            Integer attachmentCount = 0;

            if (email.binaryAttachments != null) {
                attachmentCount += email.binaryAttachments.size();
            }

            if (email.textAttachments != null) {
                attachmentCount += email.textAttachments.size();
            }

            // 9. Store raw email
            RFP_Email_Message__c newMessage =
                new RFP_Email_Message__c();

            newMessage.Email_Thread__c = threadId;
            newMessage.Mailbox__c = mailboxId;
            newMessage.Message_Id__c = messageId;
            newMessage.In_Reply_To__c = inReplyTo;
            newMessage.References__c =
                String.join(references, ' ');
            newMessage.Direction__c = 'Inbound';
            newMessage.From_Address__c = email.fromAddress;
            newMessage.To_Addresses__c =
                email.toAddresses == null
                ? null
                : String.join(email.toAddresses, ';');
            newMessage.Cc_Addresses__c =
                email.ccAddresses == null
                ? null
                : String.join(email.ccAddresses, ';');
            newMessage.Subject__c = email.subject;
            newMessage.Body_Text__c = bodyText;
            newMessage.Processing_Status__c =
                isAutoReply ? 'Ignored' : 'New';
            newMessage.Ignore_Reason__c =
                isAutoReply ? 'Automatic reply header' : null;

            // Original number of attachments received
            newMessage.Attachment_Count__c = attachmentCount;

            // Initially false; updated after successful file storage
            newMessage.Attachments_Read__c = false;

            if (String.isNotBlank(mailboxAddress)) {
                newMessage.Seen_In_Mailboxes__c = mailboxAddress;
            }

            insert newMessage;
            capturedMessageId = newMessage.Id;

            // 10. Save attachments as Salesforce Files
            if (attachmentCount > 0) {

                Boolean allAttachmentsSaved = false;

                try {
                    allAttachmentsSaved = saveAttachments(
                        email,
                        newMessage.Id,
                        attachmentCount
                    );
                } catch (Exception attachmentException) {
                    System.debug(
                        LoggingLevel.ERROR,
                        'Attachment storage error: ' +
                        attachmentException.getMessage()
                    );
                    RFP_EmailProcessingQueueable.logFailure(
                        'Capture',
                        newMessage.Id,
                        'Attachments could not be saved: ' +
                            attachmentException.getMessage()
                    );
                } 

                // True only when every received attachment is saved
                if (allAttachmentsSaved) {
                    RFP_Email_Message__c messageToUpdate =
                        new RFP_Email_Message__c(
                            Id = newMessage.Id,
                            Attachments_Read__c = true
                        );

                    update messageToUpdate;
                }
            }

            // 11. Publish event after email and attachment processing
            RFP_Email_Received__e emailEvent =
                new RFP_Email_Received__e();

            emailEvent.Email_Message_Id__c =
                newMessage.Id;
            emailEvent.Correlation_Id__c =
                String.isNotBlank(messageId)
                ? messageId
                : String.valueOf(newMessage.Id);

            if (failCaptureInTest) {
                throw new CaptureException('Forced test failure');
            }

            if (!isAutoReply) {
                Database.SaveResult published = EventBus.publish(emailEvent);
                if (!published.isSuccess()) {
                    throw new CaptureException(
                        'Processing could not be started: ' +
                        published.getErrors()
                    );
                }
            }

        } catch (Exception e) {
            System.debug(
                LoggingLevel.ERROR,
                'RFP Email Capture Error: ' + e.getMessage()
            );
            recordCaptureFailure(email, capturedMessageId, e);
        }

        return result;
    }



    private class CaptureException extends Exception {}

    @TestVisible private static Boolean failCaptureInTest = false;

    // Only headers that mean "sent by an auto-responder". Mail generated by
    // customer systems ("auto-generated") may be a real request.
    private static Boolean isAutoReplyHeader(
        Messaging.InboundEmail.Header h
    ) {
        if (h.name == null) {
            return false;
        }
        String name = h.name.toLowerCase();
        String value = h.value == null ? '' : h.value.trim().toLowerCase();
        return (name == 'auto-submitted' && value.startsWith('auto-replied')) ||
            (name == 'x-autoreply' && value != 'no') ||
            name == 'x-autorespond';
    }

    // Leaves a visible trace of an email that could not be captured. A stored
    // message is marked 'Error'; otherwise the log keeps the sender, subject
    // and Message-ID so the email can be found again. Never throws.
    private static void recordCaptureFailure(
        Messaging.InboundEmail email,
        Id messageId,
        Exception error
    ) {
        String details = error.getTypeName() + ': ' + error.getMessage();

        if (messageId != null) {
            Database.update(
                new RFP_Email_Message__c(
                    Id = messageId,
                    Processing_Status__c = 'Error',
                    Last_Error__c = details.left(32768)
                ),
                false
            );
        } else {
            details = 'Email not captured. From: ' + email.fromAddress +
                ' | Subject: ' + email.subject +
                ' | Message-ID: ' + email.messageId + ' | ' + details;
        }

        RFP_EmailProcessingQueueable.logFailure('Capture', messageId, details);
    }

    // =====================================================
    // Reply handling: keep only the newly written text
    // =====================================================

    // Start of the quoted history in common mail clients.
    // The earliest match is where the body is cut.
    private static final List<Pattern> QUOTE_MARKERS = new List<Pattern>{
        // Gmail / Apple Mail / mobile: "On Sat, Dec 19, 2026 at 6:50 PM X <x@y.com> wrote:"
        Pattern.compile('(?ims)^[ \\t]*On\\s.{1,400}?wrote:[ \\t]*$'),
        // Outlook / others: "-----Original Message-----"
        Pattern.compile('(?im)^[ \\t]*-{2,}[ \\t]*Original Message[ \\t]*-{2,}'),
        // Outlook header block: "From: ..." followed by "Sent:" or "Date:"
        Pattern.compile('(?im)^[ \\t]*\\*?From:[^\\n]*\\n[ \\t]*\\*?(Sent|Date):[^\\n]*\\n'),
        // Outlook separator line directly above the header block
        Pattern.compile('(?im)^[ \\t]*_{10,}[ \\t]*\\n[ \\t]*\\*?From:')
    };

    // A reply has In-Reply-To / References headers, or a "Re:" subject.
    // Forwards (Fw: / Fwd:) are never treated as replies, because the
    // forwarded text is the actual request.
    @TestVisible
    private static Boolean isReplyEmail(
        String subject,
        String inReplyTo,
        List<String> references
    ) {
        String s = subject == null ? '' : subject.trim().toLowerCase();

        if (s.startsWith('fw:') || s.startsWith('fwd:')) {
            return false;
        }

        return String.isNotBlank(inReplyTo) ||
            (references != null && !references.isEmpty()) ||
            s.startsWith('re:');
    }

    // Plain text: cut at the first quote marker and drop "> " lines.
    // If nothing is left, the full original text is kept.
    @TestVisible
    private static String removeQuotedReply(String text) {

        if (String.isBlank(text)) {
            return text;
        }

        String working = text.replace('\r\n', '\n').replace('\r', '\n');
        Integer cutAt = working.length();

        for (Pattern marker : QUOTE_MARKERS) {
            Matcher m = marker.matcher(working);

            if (m.find() && m.start() < cutAt) {
                cutAt = m.start();
            }
        }

        List<String> kept = new List<String>();

        for (String line : working.substring(0, cutAt).split('\n', -1)) {
            if (!line.trim().startsWith('>')) {
                kept.add(line);
            }
        }

        String result = String.join(kept, '\n').trim();

        return String.isBlank(result) ? text : result;
    }

    // HTML only mails: cut at the first quoted block.
    // If nothing is left, the full original html is kept.
    @TestVisible
    private static String removeQuotedHtml(String html) {

        if (String.isBlank(html)) {
            return html;
        }

        String lower = html.toLowerCase();
        Integer cutAt = html.length();

        for (String marker : new List<String>{
            '<div class="gmail_quote',
            '<blockquote',
            'id="divrplyfwdmsg"',
            'id="appendonsend"',
            'id="mail-editor-reference-message-container"'
        }) {
            Integer idx = lower.indexOf(marker);

            if (idx > 0 && idx < cutAt) {
                cutAt = idx;
            }
        }

        String result = html.substring(0, cutAt);

        return String.isBlank(result.stripHtmlTags())
            ? html
            : result;
    }

    // =====================================================
    // Save binary and text attachments as Salesforce Files
    // =====================================================

    private static Boolean saveAttachments(
        Messaging.InboundEmail email,
        Id emailMessageId,
        Integer expectedAttachmentCount
    ) {

        List<ContentVersion> filesToSave =
            new List<ContentVersion>();

        Integer invalidAttachmentCount = 0;

        // 1. Prepare binary attachments
        if (email.binaryAttachments != null) {

            for (
                Messaging.InboundEmail.BinaryAttachment attachment
                : email.binaryAttachments
            ) {

                if (attachment.body == null) {
                    invalidAttachmentCount++;
                    System.debug(
                        LoggingLevel.ERROR,
                        'Binary attachment has no file content: ' +
                        attachment.fileName
                    );
                    continue;
                }

                String fileName = String.isBlank(attachment.fileName)
                    ? 'attachment.bin'
                    : attachment.fileName;

                String title = fileName.length() > 255
                    ? fileName.substring(0, 255)
                    : fileName;

                ContentVersion fileRecord =
                    new ContentVersion();

                fileRecord.Title = title;
                fileRecord.PathOnClient = fileName;
                fileRecord.VersionData = attachment.body;

                // Automatically links the File to the Email Message
                fileRecord.FirstPublishLocationId = emailMessageId;

                filesToSave.add(fileRecord);
            }
        }

        // 2. Prepare text attachments
        if (email.textAttachments != null) {

            for (
                Messaging.InboundEmail.TextAttachment attachment
                : email.textAttachments
            ) {

                if (attachment.body == null) {
                    invalidAttachmentCount++;
                    System.debug(
                        LoggingLevel.ERROR,
                        'Text attachment has no file content: ' +
                        attachment.fileName
                    );
                    continue;
                }

                String fileName = String.isBlank(attachment.fileName)
                    ? 'attachment.txt'
                    : attachment.fileName;

                String title = fileName.length() > 255
                    ? fileName.substring(0, 255)
                    : fileName;

                ContentVersion fileRecord =
                    new ContentVersion();

                fileRecord.Title = title;
                fileRecord.PathOnClient = fileName;
                fileRecord.VersionData =
                    Blob.valueOf(attachment.body);

                // Automatically links the File to the Email Message
                fileRecord.FirstPublishLocationId = emailMessageId;

                filesToSave.add(fileRecord);
            }
        }

        // 3. No valid attachments available to save
        if (filesToSave.isEmpty()) {
            return false;
        }

        // 4. Save files with partial-success DML
        Database.SaveResult[] saveResults =
            Database.insert(filesToSave, false);

        Integer successfulSaveCount = 0;

        for (Integer i = 0; i < saveResults.size(); i++) {

            if (saveResults[i].isSuccess()) {

                successfulSaveCount++;

                System.debug(
                    LoggingLevel.INFO,
                    'Attachment saved successfully. ContentVersion Id: ' +
                    saveResults[i].getId()
                );

            } else {

                for (Database.Error err : saveResults[i].getErrors()) {
                    System.debug(
                        LoggingLevel.ERROR,
                        'Attachment save failed: ' +
                        err.getMessage()
                    );
                }
            }
        }

        // 5. True only when every received attachment was saved
        Boolean allSaved =
            successfulSaveCount == expectedAttachmentCount &&
            invalidAttachmentCount == 0;

        System.debug(
            LoggingLevel.INFO,
            'Attachments received: ' + expectedAttachmentCount +
            ', successfully saved: ' + successfulSaveCount +
            ', invalid attachments: ' + invalidAttachmentCount
        );

        return allSaved;
    }
}