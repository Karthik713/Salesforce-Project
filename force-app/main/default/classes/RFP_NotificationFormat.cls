/**
 * Text layout shared by every RFP bell notification, so they all look the
 * same: plain text, line breaks, bullets and Unicode symbols only (a bell
 * shows no HTML or Markdown).
 *
 *   header lines
 *
 *   <symbol> Heading (count)
 *   - one line per product: name, strength, quantity and unit when known
 *   + N more
 *
 * Blank values are left out, the same line is never listed twice, and a body
 * that is too long loses whole product lines (never half a name) and shows how
 * many are left. Display only: no queries, no DML.
 */
public class RFP_NotificationFormat {

    // Salesforce allows 750 characters in a bell body.
    public static final Integer BODY_LIMIT = 750;

    public static final String BELL = '\uD83D\uDD14';
    public static final String REQUESTED = '\uD83D\uDCE6';
    public static final String NEWLY_ADDED = '\uD83C\uDD95';
    public static final String MATCHED = '\u2705';
    public static final String UNMATCHED = '\u26A0\uFE0F';
    public static final String REJECTED = '\u274C';

    private static final String BULLET = '\u2022 ';
    private static final String DASH = ' \u2013 ';
    private static final Integer MAX_ITEM_LENGTH = 80;
    private static final Integer MAX_ITEMS_SHOWN = 25;

    /** One heading with its product lines. */
    public class Section {

        public String heading;
        public List<String> items = new List<String>();
        private Boolean showEmpty;
        private Integer shown = 0;

        // showEmpty: keep the heading with (0) when there is no product.
        public Section(String heading, List<String> lines, Boolean showEmpty) {
            this.heading = heading;
            this.showEmpty = showEmpty;

            Set<String> seen = new Set<String>();

            if (lines != null) {
                for (String line : lines) {
                    if (!String.isBlank(line) &&
                        seen.add(line.trim().toLowerCase())) {
                        items.add(line.trim().abbreviate(MAX_ITEM_LENGTH));
                    }
                }
            }
        }

        public Integer size() {
            return items.size();
        }
    }

    /** "Paracetamol 500 mg - 100 kg"; only the parts that are known. */
    public static String product(
        String name, Object strength, Decimal quantity, Object unit
    ) {
        String text = String.isBlank(name) ? 'Unnamed product' : name.trim();
        String strengthText = strength == null
            ? null : String.valueOf(strength).trim();

        // Product names usually contain the strength already.
        if (!String.isBlank(strengthText) &&
            !text.toLowerCase().replaceAll('\\s+', '').contains(
                strengthText.toLowerCase().replaceAll('\\s+', ''))) {
            text += ' ' + strengthText;
        }

        if (quantity != null) {
            // 100.00 -> 100, without the exponent stripTrailingZeros can give.
            text += DASH + (quantity.scale() > 0
                ? quantity.stripTrailingZeros() : quantity).toPlainString();

            String unitText = unit == null ? null : String.valueOf(unit).trim();
            if (!String.isBlank(unitText)) {
                text += ' ' + unitText;
            }
        }

        return text;
    }

    /** An existing "Name - 100 kg" label, shown with the same dash. */
    public static String fromLabel(String label) {
        if (String.isBlank(label)) {
            return label;
        }
        Integer idx = label.lastIndexOf(' - ');
        return idx <= 0
            ? label
            : label.substring(0, idx) + DASH + label.substring(idx + 3);
    }

    /** "Label: value", or null (the line is left out) without a value. */
    public static String field(String label, String value) {
        return String.isBlank(value) ? null : label + ': ' + value.trim();
    }

    /**
     * The complete body, at most BODY_LIMIT characters. A null header line is
     * left out; an empty one is a blank line. moreHint is added only when
     * products had to be left out; footer always (both may be null).
     */
    public static String compose(
        List<String> header,
        List<Section> sections,
        String footer,
        String moreHint
    ) {
        Integer mostShown = 0;

        for (Section section : sections) {
            section.shown = Math.min(section.size(), MAX_ITEMS_SHOWN);
            mostShown = Math.max(mostShown, section.shown);
        }

        String body = render(header, sections, footer, moreHint);

        // Too long: take one product at a time from the longest list.
        while (body.length() > BODY_LIMIT && mostShown > 0) {

            for (Section section : sections) {
                if (section.shown == mostShown) {
                    section.shown--;
                    break;
                }
            }

            mostShown = 0;
            for (Section section : sections) {
                mostShown = Math.max(mostShown, section.shown);
            }

            body = render(header, sections, footer, moreHint);
        }

        return body.length() > BODY_LIMIT ? body.abbreviate(BODY_LIMIT) : body;
    }

    /** True when the last compose() could not list every product. */
    public static Boolean isShortened(List<Section> sections) {
        for (Section section : sections) {
            if (section.shown < section.size()) {
                return true;
            }
        }
        return false;
    }

    private static String render(
        List<String> header,
        List<Section> sections,
        String footer,
        String moreHint
    ) {
        List<String> lines = new List<String>();

        for (String line : header) {
            if (line != null) {
                lines.add(line);
            }
        }

        for (Section section : sections) {

            if (section.items.isEmpty() && !section.showEmpty) {
                continue;
            }

            lines.add('');
            lines.add(section.heading + ' (' + section.size() + ')');

            for (Integer i = 0; i < section.shown; i++) {
                lines.add(BULLET + section.items[i]);
            }

            if (section.shown < section.size()) {
                lines.add('+ ' + (section.size() - section.shown) + ' more');
            }
        }

        if (!String.isBlank(moreHint) && isShortened(sections)) {
            lines.add('');
            lines.add(moreHint);
        }

        if (!String.isBlank(footer)) {
            lines.add('');
            lines.add(footer);
        }

        return String.join(lines, '\n');
    }
}