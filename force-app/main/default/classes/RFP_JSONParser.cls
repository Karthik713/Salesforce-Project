public class RFP_JSONParser {

    public class ParserInput {
        @InvocableVariable(
            label='Extracted JSON'
            required=true
        )
        public String extractedJSON;
    }

    // Individual product details
    public class ProductDetail {
        @InvocableVariable(label='Product Name')
        public String productName;

        @InvocableVariable(label='Strength')
        public String strength;

        @InvocableVariable(label='Dosage Form')
        public String dosageForm;

        @InvocableVariable(label='Quantity')
        public Decimal quantity;

        @InvocableVariable(label='Unit of Measurement')
        public String unitOfMeasurement;

        @InvocableVariable(label='Packaging')
        public String packaging;
    }

    public class ParserOutput {
        @InvocableVariable(label='Parse Success')
        public Boolean parseSuccess;

        @InvocableVariable(label='Enquiry Type')
        public String enquiryType;

        @InvocableVariable(label='Products')
        public List<ProductDetail> products;

        @InvocableVariable(label='Error Message')
        public String errorMessage;
    }

    @InvocableMethod(
        label='Parse RFP Extracted JSON'
        description='Reads enquiry type and product details from extracted JSON'
    )
    public static List<ParserOutput> parseJSON(
        List<ParserInput> requests
    ) {
        List<ParserOutput> results = new List<ParserOutput>();

        for (ParserInput request : requests) {

            ParserOutput result = new ParserOutput();
            result.parseSuccess = false;
            result.products = new List<ProductDetail>();

            try {
                if (request == null ||
                    String.isBlank(request.extractedJSON)) {

                    result.errorMessage = 'Extracted JSON is empty.';

                } else {

                    Object parsedData =
                        JSON.deserializeUntyped(request.extractedJSON);

                    if (parsedData instanceof Map<String, Object>) {

                        Map<String, Object> root =
                            (Map<String, Object>) parsedData;

                        Object enquiryData = root.get('enquiry_details');

                        if (enquiryData instanceof Map<String, Object>) {

                            Map<String, Object> enquiry =
                                (Map<String, Object>) enquiryData;

                            Object typeValue = enquiry.get('enquiry_type');

                            if (typeValue instanceof String) {
                                result.enquiryType =
                                    normalizeType((String) typeValue);
                            }

                            if (String.isBlank(result.enquiryType)) {
                                result.errorMessage =
                                    'Enquiry type is missing.';
                            } else {

                                result.parseSuccess = true;

                                Object productsData = root.get('products');

                                if (productsData instanceof List<Object>) {

                                    List<Object> productList =
                                        (List<Object>) productsData;

                                    for (Object item : productList) {

                                        if (!(item instanceof Map<String, Object>)) {
                                            continue;
                                        }

                                        Map<String, Object> productMap =
                                            (Map<String, Object>) item;

                                        ProductDetail product =
                                            new ProductDetail();

                                        product.productName =
                                            getStringValue(productMap, 'product_name');

                                        product.strength =
                                            getStringValue(productMap, 'strength');

                                        product.dosageForm =
                                            getStringValue(productMap, 'dosage_form');

                                        product.unitOfMeasurement =
                                            getStringValue(productMap, 'unit_of_measurement');

                                        product.packaging =
                                            getStringValue(productMap, 'packaging');

                                        Object quantityValue =
                                            productMap.get('quantity');

                                        if (quantityValue != null) {
                                            try {
                                                product.quantity =
                                                    Decimal.valueOf(
                                                        String.valueOf(quantityValue)
                                                    );
                                            } catch (Exception quantityError) {
                                                product.quantity = null;
                                            }
                                        }

                                        result.products.add(product);
                                    }
                                }
                            }

                        } else {
                            result.errorMessage =
                                'Enquiry details are missing or invalid.';
                        }

                    } else {
                        result.errorMessage =
                            'JSON root must be an object.';
                    }
                }

            } catch (Exception e) {
                result.parseSuccess = false;
                result.errorMessage =
                    'Unable to parse extracted JSON.';
            }

            results.add(result);
        }

        return results;
    }

    // The prompt defines Inquiry and Quotation as RFP enquiries, but the AI
    // sometimes returns those words literally.
    private static String normalizeType(String value) {
        String type = value.trim().toLowerCase();
        return new Set<String>{
            'inquiry', 'enquiry', 'quotation', 'quote', 'rfq', 'rfp'
        }.contains(type) || type.startsWith('request for')
            ? 'RFP'
            : value;
    }

    private static String getStringValue(
        Map<String, Object> data,
        String fieldName
    ) {
        Object value = data.get(fieldName);

        return value == null ? null : String.valueOf(value);
    }
}