import { LightningElement, api, wire, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getRelatedBuyers from '@salesforce/apex/SDO_SCOM_OrderSummaryGeneratorCtrl.getRelatedBuyers';
import getStores from '@salesforce/apex/SDO_SCOM_OrderSummaryGeneratorCtrl.getStores';
import generateRandomOrders from '@salesforce/apex/SDO_SCOM_OrderSummaryGeneratorCtrl.generateRandomOrders';

export default class OrderSummaryGenerator extends LightningElement {
    @api recordId;

    @track selectedStoreId = '';
    @track selectedContactId = '';
    @track numberOfOrders = 5;
    @track monthsBack = 6;

    @track storeOptions = [];
    @track contactOptions = [];
    @track isLoading = false;
    @track isFetchingContacts = true;
    @track isFetchingStores = true;

    @wire(getStores)
    wiredStores({ error, data }) {
        if (data) {
            this.storeOptions = data.map((store) => {
                return { label: store.name, value: store.id };
            });
            const defaultStore = data.find((store) => store.isDefault);
            if (defaultStore) {
                this.selectedStoreId = defaultStore.id;
            } else if (data.length > 0) {
                this.selectedStoreId = data[0].id;
            } else {
                this.selectedStoreId = '';
            }
            this.isFetchingStores = false;
        } else if (error) {
            this.showToast('Data Error', 'Failed to load stores.', 'error');
            this.isFetchingStores = false;
        }
    }

    @wire(getRelatedBuyers, { accountId: '$recordId' })
    wiredContacts({ error, data }) {
        if (data) {
            this.contactOptions = data.map((contact) => {
                return { label: contact.Name, value: contact.Id };
            });
            this.isFetchingContacts = false;
        } else if (error) {
            this.showToast(
                'Data Error',
                'Failed to load related contacts.',
                'error'
            );
            this.isFetchingContacts = false;
        }
    }

    get isButtonDisabled() {
        return (
            this.isLoading ||
            this.isFetchingContacts ||
            this.isFetchingStores ||
            !this.selectedStoreId
        );
    }

    handleStoreChange(event) {
        this.selectedStoreId = event.detail.value;
    }
    handleContactChange(event) {
        this.selectedContactId = event.detail.value;
    }
    handleOrderCountChange(event) {
        this.numberOfOrders = parseInt(event.target.value, 10);
    }
    handleMonthsChange(event) {
        this.monthsBack = parseInt(event.target.value, 10);
    }

    // Validates all lightning-input and lightning-combobox elements on the page
    validateInputs() {
        const allValid = [
            ...this.template.querySelectorAll(
                'lightning-input, lightning-combobox'
            )
        ].reduce((validSoFar, inputCmp) => {
            inputCmp.reportValidity();
            return validSoFar && inputCmp.checkValidity();
        }, true);
        return allValid;
    }

    handleGenerate() {
        // CLIENT-SIDE VALIDATION: Halt execution if inputs violate min/max rules
        if (!this.validateInputs()) {
            this.showToast(
                'Validation Error',
                'Please correct the invalid fields before proceeding.',
                'error'
            );
            return;
        }

        this.isLoading = true;
        generateRandomOrders({
            accountId: this.recordId,
            contactId: this.selectedContactId,
            numberOfOrders: this.numberOfOrders,
            monthsBack: this.monthsBack,
            webStoreId: this.selectedStoreId
        })
            .then((result) => {
                this.showToast('Operation Successful', result, 'success');
            })
            .catch((error) => {
                let errorMsg = error.body
                    ? error.body.message
                    : 'Unknown error occurred.';
                this.showToast('Execution Error', errorMsg, 'error');
            })
            .finally(() => {
                this.isLoading = false;
            });
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}