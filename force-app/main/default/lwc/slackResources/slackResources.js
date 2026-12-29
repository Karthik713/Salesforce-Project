import { LightningElement, wire } from 'lwc';
import getSlackOrgDetails from '@salesforce/apex/SlackOrgLinkController.getSlackOrgDetails';
import { track } from 'c/slackAnalytics';

const SOURCE = 'slackResources'; // tracking purpose

const ACTIONS = [
    {
        key: 'install-converse',
        label: 'Install Converse',
        description:
            'A simple, AI Demo Content Generator that builds rich, relevant content in your demo org.',
        url: 'https://app.slackconverse.com/slack/install',
        tileClass: 'slack-resources__tile slack-resources__tile--converse'
    }
];

const RESOURCES = [
    {
        key: 'demo-hub',
        label: 'Slack Demo Hub',
        description: 'Slack Demo Hub for the Simple Demo Org (SDO).',
        url: 'https://www.solutionswork.space/content/resource/kA0Ka000001YySMKA0/slack-demo-hub-for-the-simple-demo-org-sdo'
    },
    {
        key: 'demo-store',
        label: 'Demo Store - Slack Assets',
        description: 'Browse and find reusable Slack platform demo brix',
        url: 'https://www.solutionswork.space/demos/store?platform=slack'
    }
];

export default class SlackResources extends LightningElement {
    actions = ACTIONS;
    resources = RESOURCES;
    hasConnectedOrg = false;

    @wire(getSlackOrgDetails)
    wiredOrgDetails({ data, error }) {
        this.hasConnectedOrg = Boolean(data) && !error;
    }

    get showRecommendedActions() {
        return this.hasConnectedOrg;
    }

    /**
     * Tracks the click and lets the anchor navigate natively 
     */
    handleResourceClick(event) {
        const resourceKey = event.currentTarget?.dataset?.resourceKey;
        if (!resourceKey) return;

        track(SOURCE, 'Resource Opened', { resource_key: resourceKey });
    }
}