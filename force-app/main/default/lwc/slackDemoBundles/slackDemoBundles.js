import { LightningElement, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import createRecordChannels from '@salesforce/apex/SlackBundleDeployController.createRecordChannels';
import enableDemoBundle from '@salesforce/apex/SlackBundleDeployController.enableDemoBundle';
import getDemoBundles from '@salesforce/apex/SlackBundleDeployController.getDemoBundles';
import getSubscribedBundles from '@salesforce/apex/SlackBundleDeployController.getSubscribedBundles';
import getRecordChannelObjectTypes from '@salesforce/apex/SlackBundleDeployController.getRecordChannelObjectTypes';
import registerAndEnableDemoBundle from '@salesforce/apex/SlackBundleDeployController.registerAndEnableDemoBundle';
import { track as trackAnalytics } from 'c/slackAnalytics';

const SOURCE = 'slackDemoBundles';
const ERROR_CHANNEL_PREP = 'channel_prep_failed';
const ERROR_DEPLOY = 'bundle_deploy_failed';
const ERROR_ALREADY_ENABLED = 'bundle_already_enabled';

const TYPE_OPTIONS = [
    { label: 'Verified', value: 'VERIFIED' },
    { label: 'Community', value: 'DEV_SANDBOX' },
    { label: 'All', value: 'ALL' }
];

// Display names for raw Demo Zone type values (value stays DEV_SANDBOX for filtering).
const TYPE_DISPLAY_NAMES = {
    DEV_SANDBOX: 'COMMUNITY'
};

export default class SlackDemoBundles extends LightningElement {
    @track allDemoBundles = [];
    searchTerm = '';
    isLoading = false;
    errorMessage = null;
    hasError = false;
    isConfigureModalOpen = false;
    selectedBundleName = '';
    selectedBundleKey = '';
    selectedSalesforceChannels = [];
    subscribedBundles = [];
    subscribedBundlesLoaded = false;
    objectTypeOptions = [];

    // ALL is left unselected so personal bundles stay hidden until All is chosen.
    selectedTypes = ['VERIFIED', 'DEV_SANDBOX'];
    activeBundleTab = 'enabled';

    connectedCallback() {
        this.isLoading = true;
        getDemoBundles()
            .then(bundlesResult => {
                console.log('bundlesResult', bundlesResult);
                this.allDemoBundles = JSON.parse(bundlesResult).map(demoBundle =>
                    this.toBundleCard(demoBundle)
                );
                this.hasError = false;
                this.errorMessage = null;
            })
            .catch(error => {
                this.hasError = true;
                this.errorMessage =
                    error?.body?.message || error?.message || 'Unknown error';
            })
            .finally(() => {
                this.isLoading = false;
            });

        getSubscribedBundles()
            .then(bundlesResult => {
                this.subscribedBundles =
                    this.normalizeSubscribedBundles(bundlesResult);
            })
            .catch(() => {
                this.subscribedBundles = [];
            })
            .finally(() => {
                this.subscribedBundlesLoaded = true;
            });

        this.loadObjectTypeOptions();
    }

    async loadObjectTypeOptions() {
        try {
            const objectTypesResult = await getRecordChannelObjectTypes({
                salesforceOrgId: ''
            });
            console.log('objectTypesResult', objectTypesResult);
            this.objectTypeOptions =
                this.normalizeObjectTypeOptions(objectTypesResult);
        } catch (error) {
            this.objectTypeOptions = [];
            // Keep main page usable even if object-type metadata is unavailable.
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Object types unavailable',
                    message:
                        error?.body?.message ||
                        error?.message ||
                        'Could not load object types from Demo Zone.',
                    variant: 'warning'
                })
            );
        }
    }

    normalizeObjectTypeOptions(rawResponse) {
        const parsed = typeof rawResponse === 'string' ? JSON.parse(rawResponse) : rawResponse;
        const list = Array.isArray(parsed)
            ? parsed
            : Array.isArray(parsed?.items)
              ? parsed.items
              : Array.isArray(parsed?.object_types)
                ? parsed.object_types
              : [];
        const options = [];
        const seenValues = new Set();

        list.forEach(item => {
            if (typeof item === 'string') {
                const value = item.trim();
                if (value && !seenValues.has(value)) {
                    seenValues.add(value);
                    options.push({ label: value, value });
                }
                return;
            }

            const value =
                item?.id ??
                item?.object_api_name ??
                item?.objectApiName ??
                item?.api_name ??
                item?.apiName ??
                item?.object ??
                item?.name;
            if (!value || seenValues.has(value)) {
                return;
            }
            seenValues.add(value);
            const label =
                item?.label ??
                item?.display_name ??
                item?.displayName ??
                item?.object_label ??
                item?.objectLabel ??
                value;
            options.push({ label: String(label), value: String(value) });
        });

        return options;
    }

    normalizeSubscribedBundles(rawResponse) {
        const parsed =
            typeof rawResponse === 'string' ? JSON.parse(rawResponse) : rawResponse;
        const list = Array.isArray(parsed)
            ? parsed
            : Array.isArray(parsed?.subscriptions)
              ? parsed.subscriptions
              : Array.isArray(parsed?.bundles)
                ? parsed.bundles
                : Array.isArray(parsed?.items)
                  ? parsed.items
                  : [];
        return list.map((bundle, index) => ({
            ...this.toBundleCard(bundle, index),
            isActive: true
        }));
    }

    toBundleCard(demoBundle, index = 0) {
        const key = demoBundle?.key ?? demoBundle?.id ?? `bundle-${index}`;
        return {
            ...demoBundle,
            key,
            name: demoBundle?.name ?? demoBundle?.label ?? 'Unnamed bundle',
            url: `https://demo-zone.tinyspeck.com/beta/bundle-studio/${key}`,
            formattedCreatedAt: this.formatCreatedAt(demoBundle?.created_at),
            channelCount: (demoBundle?.channels ?? []).length,
            salesforceChannelCount: (demoBundle?.channels ?? []).filter(
                channel => channel?.is_salesforce_channel
            ).length,
            hasSalesforceChannels: (demoBundle?.channels ?? []).some(
                channel => channel?.is_salesforce_channel
            ),
            deployInFlight: Boolean(demoBundle?.deployInFlight),
            external_id: demoBundle?.external_id ?? '',
            ai_summary: demoBundle?.ai_summary ?? demoBundle?.aiSummary ?? '',
            like_count: demoBundle?.like_count ?? demoBundle?.likeCount ?? 0,
            subscription_count:
                demoBundle?.subscription_count ?? demoBundle?.subscriptionCount ?? 0,
            runbook_url: demoBundle?.runbook_url ?? demoBundle?.runbookUrl ?? '',
            typeLabel: this.bundleType(demoBundle)
                ? TYPE_DISPLAY_NAMES[this.bundleType(demoBundle)] ??
                  this.bundleType(demoBundle)
                : '',
            tagItems: (demoBundle?.tags ?? []).map((tag, tagIndex) => {
                const label =
                    typeof tag === 'string'
                        ? tag
                        : tag?.name ?? tag?.label ?? String(tag);
                return {
                    key: `${key}-${tagIndex}-${label}`,
                    label,
                    cssClass: `slack-demo-bundles__tag slack-demo-bundles__tag--${
                        tagIndex % 5
                    }`
                };
            })
        };
    }

    get hasSubscribedBundles() {
        return this.subscribedBundles.length > 0;
    }

    get activeBundles() {
        return this.subscribedBundles
            .map(bundle => {
                const catalog = this.allDemoBundles.find(item => item.key === bundle.key);
                if (!catalog) {
                    return bundle;
                }
                return {
                    ...catalog,
                    isActive: true,
                    deployInFlight: Boolean(bundle.deployInFlight)
                };
            })
            .sort((left, right) => this.compareByPopularity(left, right));
    }

    get activeBundlesTabLabel() {
        return `Subscribed (${this.subscribedBundles.length})`;
    }

    get browseBundlesTabLabel() {
        return `Browse All (${this.demoBundles.length})`;
    }

    formatCreatedAt(rawValue) {
        if (!rawValue) {
            return 'Created: Unknown';
        }
        const parsed = new Date(rawValue);
        if (Number.isNaN(parsed.getTime())) {
            return `Created: ${rawValue}`;
        }
        return `Created: ${new Intl.DateTimeFormat('en-US', {
            month: 'short',
            day: 'numeric',
            year: 'numeric',
            hour: 'numeric',
            minute: '2-digit'
        }).format(parsed)}`;
    }

    get activeBundleKeys() {
        return new Set(this.subscribedBundles.map(bundle => bundle.key));
    }

    get demoBundles() {
        const term = this.searchTerm.trim().toLowerCase();
        const activeKeys = this.activeBundleKeys;
        return this.allDemoBundles
            .filter(demoBundle => !activeKeys.has(demoBundle.key))
            .filter(demoBundle => {
                const type = this.bundleType(demoBundle);
                if (this.selectedTypes.includes('ALL')) {
                    return true;
                }
                // Unknown/blank types are always shown so an unexpected payload
                // shape never hides every bundle; recognised types honour the
                // selected checkboxes.
                return !type || this.selectedTypes.includes(type);
            })
            .filter(demoBundle => {
                if (!term) {
                    return true;
                }
                const haystack = [
                    demoBundle.name,
                    demoBundle.slack_section_name,
                    demoBundle.owner?.email,
                    ...demoBundle.tagItems.map(tag => tag.label)
                ]
                    .filter(Boolean)
                    .join(' ')
                    .toLowerCase();
                return haystack.includes(term);
            })
            .sort((left, right) => this.compareByPopularity(left, right));
    }

    compareByPopularity(left, right) {
        const subscriptionDiff =
            this.subscriptionCount(right) - this.subscriptionCount(left);
        if (subscriptionDiff !== 0) {
            return subscriptionDiff;
        }
        return this.likeCount(right) - this.likeCount(left);
    }

    subscriptionCount(bundle) {
        const count = Number(bundle?.subscription_count ?? bundle?.subscriptionCount);
        return Number.isFinite(count) ? count : 0;
    }

    likeCount(bundle) {
        const count = Number(bundle?.like_count ?? bundle?.likeCount);
        return Number.isFinite(count) ? count : 0;
    }

    get showNoResults() {
        const activeKeys = this.activeBundleKeys;
        const hasBundlesToBrowse = this.allDemoBundles.some(
            bundle => !activeKeys.has(bundle.key)
        );
        return hasBundlesToBrowse && this.demoBundles.length === 0;
    }

    get typeOptions() {
        return TYPE_OPTIONS.map(option => {
            const checked = this.selectedTypes.includes(option.value);
            return {
                ...option,
                checked,
                buttonClass: checked
                    ? 'slack-demo-bundles__type slack-demo-bundles__type--selected'
                    : 'slack-demo-bundles__type'
            };
        });
    }

    bundleType(demoBundle) {
        const raw =
            demoBundle?.type ??
            demoBundle?.bundle_type ??
            demoBundle?.bundleType ??
            '';
        return String(raw).toUpperCase();
    }

    handleBundleTabActive(event) {
        this.activeBundleTab = event.target.value;
    }

    handleSearch(event) {
        this.searchTerm = event.target.value;
    }

    handleTypeToggle(event) {
        const value = event.currentTarget.dataset.type;
        if (!value) {
            return;
        }
        if (value === 'ALL') {
            this.selectedTypes = this.selectedTypes.includes('ALL')
                ? ['VERIFIED', 'DEV_SANDBOX']
                : ['ALL'];
            return;
        }
        const withoutAll = this.selectedTypes.filter(type => type !== 'ALL');
        this.selectedTypes = withoutAll.includes(value)
            ? withoutAll.filter(type => type !== value)
            : [...withoutAll, value];
    }

    async handleDeployDemoBundle(event) {
        const bundleKey =
            event?.detail?.bundleKey || event?.currentTarget?.dataset?.bundleKey;
        if (!bundleKey || this.activeBundleKeys.has(bundleKey)) {
            return;
        }

        trackAnalytics(SOURCE, 'Bundle Deploy Requested', { bundle_key: bundleKey });
        this.setBundleDeployState(bundleKey, true);
        try {
            await enableDemoBundle({ demoZoneBundleKey: bundleKey });
            this.markBundleActive(bundleKey);
            trackAnalytics(SOURCE, 'Bundle Deploy Resolved', {
                bundle_key: bundleKey,
                outcome: 'success'
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'Bundle request sent.',
                    variant: 'success'
                })
            );
        } catch (error) {
            trackAnalytics(SOURCE, 'Bundle Deploy Resolved', {
                bundle_key: bundleKey,
                outcome: 'error',
                error_code: this.deployErrorCode(error, ERROR_DEPLOY)
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Request failed',
                    message:
                        error?.body?.message ||
                        error?.message ||
                        'Unable to process this bundle request.',
                    variant: 'error'
                })
            );
        } finally {
            this.setBundleDeployState(bundleKey, false);
        }
    }

    async handleDeployConfiguredBundle(event) {
        const bundleKey = event?.detail?.bundleKey;
        const channels = event?.detail?.channels ?? [];
        const recordKeys = channels.map(channel =>
            String(channel.recordId).substring(0, 15)
        );
        if (
            !bundleKey ||
            !channels.length ||
            new Set(recordKeys).size !== recordKeys.length ||
            this.activeBundleKeys.has(bundleKey)
        ) {
            return;
        }

        trackAnalytics(SOURCE, 'Bundle Deploy Requested', { bundle_key: bundleKey });
        this.setBundleDeployState(bundleKey, true);
        let stageErrorCode = ERROR_CHANNEL_PREP;
        try {
            const readyRecordIds = await createRecordChannels({
                recordIds: channels.map(channel => channel.recordId)
            });
            const readyIds = new Set(
                (readyRecordIds || []).map(recordId =>
                    String(recordId).substring(0, 15)
                )
            );
            const registrations = channels
                .filter(
                    channel =>
                        readyIds.has(String(channel.recordId).substring(0, 15)) &&
                        channel.external_id
                )
                .map(channel => ({
                    recordId: channel.recordId,
                    externalId: channel.external_id
                }));
            if (!readyIds.size) {
                throw new Error(
                    'Record channels were not created for the selected records.'
                );
            }
            if (!registrations.length) {
                throw new Error(
                    'Record channels were created, but none have an external id to register.'
                );
            }
            stageErrorCode = ERROR_DEPLOY;
            await registerAndEnableDemoBundle({
                demoZoneBundleKey: bundleKey,
                channels: registrations
            });
            this.markBundleActive(bundleKey);
            trackAnalytics(SOURCE, 'Bundle Deploy Resolved', {
                bundle_key: bundleKey,
                outcome: 'success'
            });
            const skippedCount = channels.length - registrations.length;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message:
                        skippedCount > 0
                            ? 'Bundle deployed. Some record channels could not be created.'
                            : 'Record channels created and bundle deployed.',
                    variant: skippedCount > 0 ? 'warning' : 'success'
                })
            );
            this.isConfigureModalOpen = false;
        } catch (error) {
            trackAnalytics(SOURCE, 'Bundle Deploy Resolved', {
                bundle_key: bundleKey,
                outcome: 'error',
                error_code: this.deployErrorCode(error, stageErrorCode)
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Deploy failed',
                    message:
                        error?.body?.message ||
                        error?.message ||
                        'Unable to deploy this bundle.',
                    variant: 'error'
                })
            );
        } finally {
            this.setBundleDeployState(bundleKey, false);
        }
    }

    markBundleActive(bundleKey) {
        if (this.subscribedBundles.some(bundle => bundle.key === bundleKey)) {
            this.subscribedBundles = this.subscribedBundles.map(bundle =>
                bundle.key === bundleKey ? { ...bundle, isActive: true } : bundle
            );
            return;
        }
        const source = this.allDemoBundles.find(bundle => bundle.key === bundleKey);
        if (!source) {
            return;
        }
        this.subscribedBundles = [
            ...this.subscribedBundles,
            { ...source, isActive: true, deployInFlight: false }
        ];
    }

    deployErrorCode(error, fallback) {
        const message = String(
            error?.body?.message || error?.message || ''
        ).toLowerCase();
        if (message.includes('already enabled')) {
            return ERROR_ALREADY_ENABLED;
        }
        return fallback;
    }

    handleConfigureDemoBundle(event) {
        const bundleKey =
            event?.detail?.bundleKey || event?.currentTarget?.dataset?.bundleKey;
        const bundleName =
            event?.detail?.bundleName || event?.currentTarget?.dataset?.bundleName;
        if (!bundleKey) {
            return;
        }
        if (!this.objectTypeOptions.length) {
            this.loadObjectTypeOptions();
        }
        const selectedBundle =
            this.allDemoBundles.find(bundle => bundle.key === bundleKey) ??
            this.subscribedBundles.find(bundle => bundle.key === bundleKey);
        this.selectedSalesforceChannels = (selectedBundle?.channels ?? [])
            .filter(channel => channel?.is_salesforce_channel)
            .map((channel, index) => ({
                key: `${bundleKey}-${index}-${channel?.name ?? 'channel'}`,
                name: channel?.name || 'Unnamed channel',
                external_id: channel?.external_id ?? '',
                recordId: null
            }));
        this.selectedBundleKey = bundleKey;
        this.selectedBundleName = bundleName || bundleKey;
        this.isConfigureModalOpen = true;
    }

    handleCloseConfigureModal() {
        this.isConfigureModalOpen = false;
    }

    get isSelectedBundleActive() {
        return this.activeBundleKeys.has(this.selectedBundleKey);
    }

    get isSelectedBundleDeploying() {
        return [...this.allDemoBundles, ...this.subscribedBundles].some(
            bundle =>
                bundle.key === this.selectedBundleKey && bundle.deployInFlight
        );
    }

    setBundleDeployState(bundleKey, deployInFlight) {
        const update = bundles =>
            bundles.map(bundle =>
                bundle.key === bundleKey ? { ...bundle, deployInFlight } : bundle
            );
        this.allDemoBundles = update(this.allDemoBundles);
        this.subscribedBundles = update(this.subscribedBundles);
    }

    get titleLabel() {
        return `Demo Bundles`;
    }
}