/** Tests the layout shared by the RFP bell notifications. No data is needed. */
@IsTest
private class RFP_NotificationFormatTest {

    private static final String BULLET = '\u2022 ';
    private static final String DASH = ' \u2013 ';

    @IsTest
    static void productShowsOnlyWhatIsKnown() {
        System.assertEquals('Paracetamol 500 mg' + DASH + '100 kg',
            RFP_NotificationFormat.product('Paracetamol', '500 mg', 100.00, 'kg'));
        System.assertEquals('Paracetamol 500 mg' + DASH + '100 kg',
            RFP_NotificationFormat.product(' Paracetamol 500mg ', '500 mg', 100, 'kg')
                .replace('500mg', '500 mg'), 'The strength is not repeated.');
        System.assertEquals('Vitamin B' + DASH + '2.5',
            RFP_NotificationFormat.product('Vitamin B', null, 2.50, ' '));
        System.assertEquals('Vitamin B',
            RFP_NotificationFormat.product('Vitamin B', '', null, 'kg'),
            'A unit without a quantity is not shown.');
        System.assertEquals('Unnamed product',
            RFP_NotificationFormat.product(null, null, null, null));
        System.assertEquals('X' + DASH + '1000',
            RFP_NotificationFormat.product('X', null, 1000, null), 'No exponent.');
    }

    @IsTest
    static void labelAndFieldHelpers() {
        System.assertEquals('Co-trimoxazole 480 mg' + DASH + '5 KG',
            RFP_NotificationFormat.fromLabel('Co-trimoxazole 480 mg - 5 KG'));
        System.assertEquals('No quantity', RFP_NotificationFormat.fromLabel('No quantity'));
        System.assertEquals(null, RFP_NotificationFormat.fromLabel(null));
        System.assertEquals('Customer: Ramu Reddy',
            RFP_NotificationFormat.field('Customer', ' Ramu Reddy '));
        System.assertEquals(null, RFP_NotificationFormat.field('Account', ' '));
    }

    @IsTest
    static void bodyHasNoBlankValuesAndNoDuplicates() {
        List<RFP_NotificationFormat.Section> sections =
            new List<RFP_NotificationFormat.Section>{
                new RFP_NotificationFormat.Section('Matched Products',
                    new List<String>{ 'A' + DASH + '1 kg', 'a' + DASH + '1 KG', null, ' ' },
                    true),
                new RFP_NotificationFormat.Section('Unmatched Products', null, true),
                new RFP_NotificationFormat.Section('Rejected Products',
                    new List<String>(), false)
            };

        String body = RFP_NotificationFormat.compose(
            new List<String>{ 'New Lead: Ramu Reddy', null, '', 'Total: 1' },
            sections, 'Please review.', 'Open the record.');

        System.assertEquals(
            'New Lead: Ramu Reddy\n\nTotal: 1\n\n'
            + 'Matched Products (1)\n' + BULLET + 'A' + DASH + '1 kg\n\n'
            + 'Unmatched Products (0)\n\n'
            + 'Please review.', body);
        System.assertEquals(1, sections[0].size());
        System.assertEquals(false, RFP_NotificationFormat.isShortened(sections));
    }

    @IsTest
    static void longBodyKeepsWholeLinesAndCountsTheRest() {
        List<String> matched = new List<String>();
        List<String> unmatched = new List<String>();
        for (Integer i = 1; i <= 200; i++) {
            matched.add('Matched product with a long name ' + i + DASH + i + ' kg');
            unmatched.add('Unmatched product with a long descriptive name '
                + i + DASH + i + ' kg');
        }
        List<RFP_NotificationFormat.Section> sections =
            new List<RFP_NotificationFormat.Section>{
                new RFP_NotificationFormat.Section('Matched', matched, true),
                new RFP_NotificationFormat.Section('Unmatched', unmatched, true)
            };

        String body = RFP_NotificationFormat.compose(
            new List<String>{ 'Existing Lead: X' }, sections, null, 'Open RFP-1.');

        System.assert(body.length() <= RFP_NotificationFormat.BODY_LIMIT,
            'Length: ' + body.length());
        System.assertEquals(true, RFP_NotificationFormat.isShortened(sections));
        System.assert(body.endsWith('\n\nOpen RFP-1.'), body);

        Integer shown = 0;
        Integer more = 0;
        for (String line : body.split('\n')) {
            if (line.startsWith(BULLET)) {
                shown++;
                System.assert(line.endsWith(' kg') && line.length() <= 82, line);
            } else if (line.startsWith('+ ')) {
                more += Integer.valueOf(line.substringBetween('+ ', ' more'));
            }
        }
        System.assert(shown >= 6, 'Both lists keep products: ' + body);
        System.assertEquals(400, shown + more, 'Every product is listed or counted.');
        System.assert(body.contains('Matched (200)') && body.contains('Unmatched (200)'));
    }

    // Even without any product line the limit holds.
    @IsTest
    static void veryLongHeaderIsCut() {
        String body = RFP_NotificationFormat.compose(
            new List<String>{ 'x'.repeat(900) },
            new List<RFP_NotificationFormat.Section>(), null, null);
        System.assertEquals(RFP_NotificationFormat.BODY_LIMIT, body.length());
    }
}