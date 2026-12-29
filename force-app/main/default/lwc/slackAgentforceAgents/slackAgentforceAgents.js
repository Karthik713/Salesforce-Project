import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import activateAgent from '@salesforce/apex/SlackAgentforceAgentsController.activateAgent';
import getAgents from '@salesforce/apex/SlackAgentforceAgentsController.getAgents';
import getSlackOrgDetails from '@salesforce/apex/SlackOrgLinkController.getSlackOrgDetails';
import { track } from 'c/slackAnalytics';

const SOURCE = 'slackAgentforceAgents';

export default class SlackAgentforceAgents extends LightningElement {
    @api embedded = false;
    _orgDetails;
    activeAgentTab = 'review';
    inReviewAgents = [];
    activeAgents = [];
    isLoading = true;
    agentsLoaded = false;
    hasError = false;
    errorMessage = '';
    activatingName = '';
    agentsWireResult;

    connectedCallback() {
        if (this.embedded) {
            return;
        }
        track(SOURCE, 'App Opened');
    }

    // Wired as a function rather than a bare property so both branches are
    // observable: getSlackOrgDetails throws when Slack__mdt has no row, and
    // that "not connected" state is exactly what we want to measure.
    @wire(getSlackOrgDetails)
    wiredOrgDetails({ data, error }) {
        if (this.embedded) {
            return;
        }
        if (data) {
            this._orgDetails = data;
            track(SOURCE, 'Org Details Loaded', { org_connected: true });
        } else if (error) {
            this._orgDetails = undefined;
            track(SOURCE, 'Org Details Loaded', { org_connected: false });
        }
    }

    @wire(getAgents)
    wiredAgents(result) {
        this.agentsWireResult = result;
        const { data, error } = result;
        if (data === undefined && error === undefined) {
            return;
        }
        if (error) {
            this.inReviewAgents = [];
            this.activeAgents = [];
            this.agentsLoaded = true;
            this.isLoading = false;
            this.hasError = true;
            this.errorMessage =
                error?.body?.message || error?.message || 'Unable to load agents.';
            return;
        }

        const grouped = this.groupAgents(data);
        this.inReviewAgents = grouped.inReview;
        this.activeAgents = grouped.active;
        this.agentsLoaded = true;
        this.isLoading = false;
        this.hasError = false;
        this.errorMessage = '';
    }

    get orgDetails() {
        return this._orgDetails;
    }

    get showOrgDetails() {
        return !this.embedded;
    }

    get containerClass() {
        return this.embedded
            ? 'slack-agentforce-agents slack-agentforce-agents--embedded'
            : 'slack-agentforce-agents';
    }

    get showCardHeader() {
        return !this.embedded;
    }

    get panelClass() {
        return this.embedded ? '' : 'slds-card';
    }

    get panelBodyClass() {
        return this.embedded ? '' : 'slds-card__body slds-card__body_inner';
    }

    get inReviewTabLabel() {
        return `In Review (${this.inReviewAgents.length})`;
    }

    get activeAgentsTabLabel() {
        return `Active Agents (${this.activeAgents.length})`;
    }

    get hasInReviewAgents() {
        return this.inReviewAgents.length > 0;
    }

    get hasActiveAgents() {
        return this.activeAgents.length > 0;
    }

    get showEmptyInReview() {
        return this.agentsLoaded && !this.hasError && !this.hasInReviewAgents;
    }

    get showEmptyActive() {
        return this.agentsLoaded && !this.hasError && !this.hasActiveAgents;
    }

    handleAgentTabActive(event) {
        this.activeAgentTab = event.target.value;
    }

    async handleActivate(event) {
        const agentName = event.currentTarget.dataset.name;
        if (!agentName || this.activatingName) {
            return;
        }

        this.activatingName = agentName;
        this.inReviewAgents = this.inReviewAgents.map((agent) => ({
            ...agent,
            isActivating: agent.name === agentName
        }));

        try {
            await activateAgent({ agentName });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Agent activation requested',
                    message: agentName,
                    variant: 'success'
                })
            );
            try {
                await refreshApex(this.agentsWireResult);
            } catch (refreshError) {
                this.errorMessage =
                    refreshError?.body?.message ||
                    refreshError?.message ||
                    'Agent activation was requested, but the list could not be refreshed.';
                this.hasError = true;
            }
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Activate failed',
                    message: error?.body?.message || error?.message || 'Unable to activate agent.',
                    variant: 'error'
                })
            );
        } finally {
            this.activatingName = '';
            this.inReviewAgents = this.inReviewAgents.map((agent) => ({
                ...agent,
                isActivating: false
            }));
        }
    }

    groupAgents(rawResponse) {
        let parsed = rawResponse;
        if (typeof rawResponse === 'string') {
            try {
                parsed = JSON.parse(rawResponse);
            } catch (parseError) {
                return { inReview: [], active: [] };
            }
        }

        const grouped = this.readGroupedPayload(parsed);
        if (grouped) {
            return grouped;
        }

        const inReview = [];
        const active = [];
        this.readAgentList(parsed).forEach((agent, index) => {
            const card = this.toAgentCard(agent, index);
            if (card.isInReview) {
                inReview.push(card);
            } else {
                active.push(card);
            }
        });
        return { inReview, active };
    }

    readGroupedPayload(parsed) {
        if (!parsed || Array.isArray(parsed) || typeof parsed !== 'object') {
            return null;
        }
        const inReviewSource =
            parsed.in_review ?? parsed.inReview ?? parsed.review_agents ?? parsed.reviewAgents;
        const activeSource =
            parsed.active ??
            parsed.active_agents ??
            parsed.activeAgents ??
            parsed.published;
        if (!Array.isArray(inReviewSource) && !Array.isArray(activeSource)) {
            return null;
        }
        return {
            inReview: (Array.isArray(inReviewSource) ? inReviewSource : []).map(
                (agent, index) => this.toAgentCard(agent, index, true)
            ),
            active: (Array.isArray(activeSource) ? activeSource : []).map((agent, index) =>
                this.toAgentCard(agent, index, false)
            )
        };
    }

    readAgentList(parsed) {
        if (Array.isArray(parsed)) {
            return parsed;
        }
        if (!parsed || typeof parsed !== 'object') {
            return [];
        }
        const list =
            parsed.agents ?? parsed.items ?? parsed.data ?? parsed.results ?? parsed.records;
        return Array.isArray(list) ? list : [];
    }

    toAgentCard(agent, index, forceInReview) {
        const source = agent?.agent && typeof agent.agent === 'object' ? agent.agent : agent;
        const status = String(
            agent?.status ??
                source?.status ??
                agent?.agent_status ??
                source?.agent_status ??
                agent?.agentStatus ??
                source?.agentStatus ??
                agent?.state ??
                source?.state ??
                ''
        ).trim();
        const normalizedStatus = status.toUpperCase().replace(/[\s-]+/g, '_');
        const statusIsReview =
            normalizedStatus === 'REQUESTED' ||
            normalizedStatus === 'UNAVAILABLE' ||
            normalizedStatus.includes('REVIEW') ||
            normalizedStatus === 'PENDING' ||
            normalizedStatus === 'SUBMITTED' ||
            normalizedStatus === 'DRAFT';
        const isInReview = forceInReview === undefined ? statusIsReview : forceInReview;
        const key = String(
            source?.id ?? source?.agent_id ?? source?.agentId ?? source?.key ?? `agent-${index}`
        );
        const summary = String(
            source?.ai_summary ??
                source?.aiSummary ??
                source?.description ??
                source?.summary ??
                ''
        ).trim();

        return {
            key,
            name:
                source?.name ??
                source?.label ??
                source?.title ??
                source?.developer_name ??
                source?.developerName ??
                'Unnamed agent',
            statusLabel: this.formatStatus(status) || (isInReview ? 'In Review' : 'Active'),
            summary,
            hasSummary: Boolean(summary),
            isInReview,
            showActivate: normalizedStatus === 'REQUESTED',
            isActivating: false
        };
    }

    formatStatus(status) {
        if (!status) {
            return '';
        }
        return status
            .toLowerCase()
            .replace(/[_-]+/g, ' ')
            .replace(/\b\w/g, (character) => character.toUpperCase());
    }
}