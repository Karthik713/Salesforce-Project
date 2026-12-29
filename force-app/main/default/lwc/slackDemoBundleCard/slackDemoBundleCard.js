import { LightningElement, api } from 'lwc';

export default class SlackDemoBundleCard extends LightningElement {
    @api bundle;

    get summary() {
        return this.bundle?.ai_summary ?? this.bundle?.aiSummary ?? '';
    }

    get likeCount() {
        return this.safeCount(this.bundle?.like_count ?? this.bundle?.likeCount);
    }

    get subscriptionCount() {
        return this.safeCount(
            this.bundle?.subscription_count ?? this.bundle?.subscriptionCount
        );
    }

    get isVerified() {
        const type = String(
            this.bundle?.type ??
                this.bundle?.bundle_type ??
                this.bundle?.bundleType ??
                ''
        ).toUpperCase();
        return type === 'VERIFIED';
    }

    get showConfigure() {
        return Boolean(this.bundle?.hasSalesforceChannels) && !this.bundle?.isActive;
    }

    get showSubscribe() {
        return !this.bundle?.hasSalesforceChannels && !this.bundle?.isActive;
    }

    get runbookUrl() {
        const value = this.bundle?.runbook_url ?? this.bundle?.runbookUrl ?? '';
        const url = String(value).trim();
        return /^https?:\/\//i.test(url) ? url : '';
    }

    get showDemoGuide() {
        return Boolean(this.runbookUrl);
    }

    handleDeployClick() {
        this.dispatchEvent(
            new CustomEvent('deploy', {
                detail: {
                    bundleKey: this.bundle?.key
                }
            })
        );
    }

    handleConfigureClick() {
        this.dispatchEvent(
            new CustomEvent('configure', {
                detail: {
                    bundleKey: this.bundle?.key,
                    bundleName: this.bundle?.name
                }
            })
        );
    }

    safeCount(value) {
        const count = Number(value);
        return Number.isFinite(count) ? count : 0;
    }
}