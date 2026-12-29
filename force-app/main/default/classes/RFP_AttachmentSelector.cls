/**
 * Picks the one attachment of an email that is sent to the AI: a PDF first,
 * then any other document, and an image only when there is nothing else (so a
 * signature logo never replaces the real document). Largest file wins a tie.
 */
public without sharing class RFP_AttachmentSelector {

    private static final Set<String> IMAGE_TYPES = new Set<String>{
        'PNG', 'JPG', 'JPEG', 'GIF', 'BMP', 'SVG', 'TIFF', 'WEBP'
    };

    public class Input {
        @InvocableVariable(label='Email Message Id' required=true)
        public Id emailMessageId;
    }

    public class Output {
        @InvocableVariable(label='Content Document Id')
        public Id documentId;
    }

    @InvocableMethod(label='Select RFP Attachment')
    public static List<Output> pickAttachment(List<Input> inputs) {

        Set<Id> messageIds = new Set<Id>();
        for (Input input : inputs) {
            messageIds.add(input.emailMessageId);
        }

        Map<Id, ContentDocumentLink> best =
            new Map<Id, ContentDocumentLink>();

        for (ContentDocumentLink link : [
            SELECT LinkedEntityId, ContentDocumentId,
                   ContentDocument.FileType, ContentDocument.ContentSize
            FROM ContentDocumentLink
            WHERE LinkedEntityId IN :messageIds
        ]) {
            ContentDocumentLink current = best.get(link.LinkedEntityId);
            if (current == null || isBetter(link, current)) {
                best.put(link.LinkedEntityId, link);
            }
        }

        List<Output> outputs = new List<Output>();
        for (Input input : inputs) {
            Output output = new Output();
            ContentDocumentLink link = best.get(input.emailMessageId);
            if (link != null) {
                output.documentId = link.ContentDocumentId;
            }
            outputs.add(output);
        }
        return outputs;
    }

    private static Boolean isBetter(
        ContentDocumentLink candidate,
        ContentDocumentLink current
    ) {
        Integer candidateRank = rank(candidate.ContentDocument.FileType);
        Integer currentRank = rank(current.ContentDocument.FileType);

        if (candidateRank != currentRank) {
            return candidateRank > currentRank;
        }

        return candidate.ContentDocument.ContentSize >
            current.ContentDocument.ContentSize;
    }

    @TestVisible
    private static Integer rank(String fileType) {
        String type = fileType == null ? '' : fileType.toUpperCase();
        if (type == 'PDF') {
            return 2;
        }
        return IMAGE_TYPES.contains(type) ? 0 : 1;
    }
}