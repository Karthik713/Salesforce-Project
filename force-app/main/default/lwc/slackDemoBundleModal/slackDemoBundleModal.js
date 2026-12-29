import { LightningElement, api } from 'lwc';

export default class SlackDemoBundleModal extends LightningElement {
    @api bundleName = '';
    @api bundleKey = '';
    @api isDeploying = false;
    @api isActive = false;

    selectedChannels = [];
    _objectTypeOptions = [];

    @api
    get objectTypeOptions() {
        return this._objectTypeOptions;
    }

    set objectTypeOptions(value) {
        this._objectTypeOptions = Array.isArray(value) ? value : [];
        this.applyDefaultObjectType();
    }

    @api
    get channels() {
        return this.selectedChannels;
    }

    set channels(value) {
        this.selectedChannels = (value ?? []).map(channel => ({
            ...channel,
            objectType: channel.objectType || this.defaultObjectType,
            recordId: channel.recordId ?? null
        }));
    }

    get hasChannels() {
        return this.selectedChannels.length > 0;
    }

    get duplicateRecordGroups() {
        const channelsByRecord = new Map();
        this.selectedChannels.forEach(channel => {
            const recordKey = this.recordKey(channel.recordId);
            if (!recordKey) {
                return;
            }
            const channelNames = channelsByRecord.get(recordKey) ?? [];
            channelNames.push(channel.name);
            channelsByRecord.set(recordKey, channelNames);
        });
        return [...channelsByRecord.values()].filter(
            channelNames => channelNames.length > 1
        );
    }

    get hasDuplicateRecords() {
        return this.duplicateRecordGroups.length > 0;
    }

    get duplicateRecordWarning() {
        const groups = this.duplicateRecordGroups;
        if (!groups.length) {
            return '';
        }
        const sharedChannels = groups
            .map(channelNames => this.formatChannelList(channelNames))
            .join('; ');
        return `The same record is selected for ${sharedChannels}. Choose a different record for each channel.`;
    }

    get allRecordsSelected() {
        return (
            this.selectedChannels.length > 0 &&
            this.selectedChannels.every(channel => channel.recordId)
        );
    }

    get showDeploy() {
        return this.allRecordsSelected && !this.isActive;
    }

    get isDeployDisabled() {
        return this.isDeploying || this.hasDuplicateRecords;
    }

    get defaultObjectType() {
        return this._objectTypeOptions[0]?.value ?? '';
    }

    applyDefaultObjectType() {
        const defaultObjectType = this.defaultObjectType;
        if (!defaultObjectType) {
            return;
        }
        this.selectedChannels = this.selectedChannels.map(channel => ({
            ...channel,
            objectType: channel.objectType || defaultObjectType
        }));
    }

    recordKey(recordId) {
        if (!recordId) {
            return '';
        }
        // 15- and 18-character Ids for the same record share the first 15 characters.
        return String(recordId).substring(0, 15);
    }

    formatChannelList(channelNames) {
        const labels = channelNames.map(name => `#${name}`);
        if (labels.length < 2) {
            return labels[0] ?? '';
        }
        if (labels.length === 2) {
            return `${labels[0]} and ${labels[1]}`;
        }
        return `${labels.slice(0, -1).join(', ')}, and ${labels[labels.length - 1]}`;
    }

    handleObjectTypeChange(event) {
        const channelKey = event.currentTarget.dataset.channelKey;
        const objectType = event.detail.value;
        this.selectedChannels = this.selectedChannels.map(channel =>
            channel.key === channelKey
                ? { ...channel, objectType, recordId: null }
                : channel
        );
    }

    handleRecordChange(event) {
        const channelKey = event.currentTarget.dataset.channelKey;
        const recordId = event.detail.recordId || null;
        this.selectedChannels = this.selectedChannels.map(channel =>
            channel.key === channelKey ? { ...channel, recordId } : channel
        );
    }

    handleClose() {
        this.dispatchEvent(new CustomEvent('close'));
    }

    handleDeploy() {
        if (!this.showDeploy || this.isDeployDisabled) {
            return;
        }
        this.dispatchEvent(
            new CustomEvent('deploy', {
                detail: {
                    bundleKey: this.bundleKey,
                    channels: this.selectedChannels.filter(channel => channel.recordId)
                }
            })
        );
    }
}