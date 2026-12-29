import { LightningElement } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getOrgUsers from '@salesforce/apex/SlackOrgLinkController.getOrgUsers';
import getAllSlackUsers from '@salesforce/apex/SlackOrgLinkController.getAllSlackUsers';
import getUserMagicLink from '@salesforce/apex/SlackOrgLinkController.getUserMagicLink';
import getSalesforceUsers from '@salesforce/apex/SlackUsersController.getSalesforceUsers';
import addUsers from '@salesforce/apex/SlackUsersController.addUsers';
import { track } from 'c/slackAnalytics';

// Stable prefix of SlackOrgLinkController.DETAILS_MISSING_MESSAGE — used to
// distinguish "Slack Org not connected" from a real callout failure.
const NOT_CONNECTED_MESSAGE_PREFIX = 'No Slack Org details';

const SOURCE = 'slackUsersList'; // tracking purpose

const SEARCH_TRACK_DEBOUNCE_MS = 500; 

export default class SlackUsersList extends LightningElement {
    usersData;
    usersError;
    loading = true;
    // true once getOrgUsers returns successfully; false when the controller
    // signals Slack__mdt has no row (brix not installed); undefined while
    // loading or on a generic error so neither empty state shows.
    slackOrgConnected;
    loginInFlight = new Set();
    searchTerm = '';
    isAddModalOpen = false;
    allSlackUsers = [];
    salesforceUsers = [];
    _userRows = [];
    _nextUserRowId = 0;
    isSlackUsersLoading = false;
    isSalesforceUsersLoading = false;
    isAddingUsers = false;
    slackUsersModalError;
    salesforceUsersModalError;
    _searchTrackTimer;
    _addModalFocused = false;
    _slackUsersRequest = 0;
    _salesforceUsersRequest = 0;

    connectedCallback() {
        this.loadUsers();
    }

    disconnectedCallback() {
        clearTimeout(this._searchTrackTimer);
    }

    renderedCallback() {
        if (!this.isAddModalOpen) {
            this._addModalFocused = false;
            return;
        }
        if (this._addModalFocused) {
            return;
        }
        const closeButton = this.template.querySelector('[data-add-close]');
        closeButton?.focus();
        this._addModalFocused = true;
    }

    async loadUsers() {
        this.loading = true;
        this.usersError = undefined;
        const startedAt = Date.now();
        let outcome = 'success';
        let errorCode;
        try {
            this.usersData = await getOrgUsers();
            this.slackOrgConnected = true;
        } catch (err) {
            const msg = err?.body?.message || err?.message || '';
            if (msg.startsWith(NOT_CONNECTED_MESSAGE_PREFIX)) {
                this.slackOrgConnected = false;
                this.usersData = [];
                outcome = 'not_connected';
                errorCode = 'not_connected';
            } else {
                this.usersError = err;
                this.usersData = undefined;
                outcome = 'error';
                errorCode = 'callout_failed';
            }
        } finally {
            this.loading = false;
            if (Array.isArray(this.usersData)) {
                this.dispatchEvent(
                    new CustomEvent('userscount', {
                        detail: { count: this.users.length }
                    })
                );
            }
            track(SOURCE, 'Users Loaded', {
                outcome,
                error_code: errorCode,
                user_count: this.users.length,
                duration_ms: Date.now() - startedAt
            });
        }
    }

    get isLoading() {
        return this.loading;
    }

    get hasError() {
        return Boolean(this.usersError);
    }

    get errorMessage() {
        const err = this.usersError;
        if (!err) return null;
        return err.body?.message || err.message || 'Unknown error loading Slack users.';
    }

    get users() {
        return this.usersData ?? [];
    }

    get hasUsers() {
        return this.users.length > 0;
    }

    get visibleUsers() {
        const term = this.searchTerm.trim().toLowerCase();
        if (!term) return this.users;
        return this.users.filter((u) => {
            const haystack = [u.displayName, u.slackUserName, u.email]
                .filter(Boolean)
                .join(' ')
                .toLowerCase();
            return haystack.includes(term);
        });
    }

    get hasVisibleUsers() {
        return this.visibleUsers.length > 0;
    }

    get isSearchDisabled() {
        return this.isLoading || this.hasError || !this.hasUsers;
    }

    get showUserTools() {
        return !this.isLoading && !this.hasError && !this.showBrixMissing;
    }

    // Brix-not-installed empty state: shown when the gate returned false.
    get showBrixMissing() {
        return !this.isLoading && !this.hasError && this.slackOrgConnected === false;
    }

    // Connected-but-no-users empty state: distinct from the brix-missing case
    // so presenters know whether the issue is install vs. data.
    get showEmpty() {
        return (
            !this.isLoading &&
            !this.hasError &&
            this.slackOrgConnected === true &&
            !this.hasUsers
        );
    }

    get showNoMatches() {
        return this.hasUsers && !this.hasVisibleUsers && this.searchTerm.trim().length > 0;
    }

    get mappedUsersMessage() {
        const count = this.mappedSalesforceUserCount;
        return count === 1 ? '1 user is currently mapped.' : `${count} users are currently mapped.`;
    }

    get mappedSalesforceUserCount() {
        if (
            this.isSlackUsersLoading ||
            this.isSalesforceUsersLoading ||
            this.allSlackUsers.length === 0
        ) {
            return this.users.length;
        }
        const slackEmails = this.slackEmails;
        return this.salesforceUsers.filter(
            (user) =>
                user.federationIdentifier &&
                slackEmails.has(user.federationIdentifier.trim().toLowerCase())
        ).length;
    }

    get mappedFederationIds() {
        return new Set(
            this.salesforceUsers
                .filter((user) => user.federationIdentifier)
                .map((user) => user.federationIdentifier.trim().toLowerCase())
        );
    }

    get slackEmails() {
        return new Set(
            this.allSlackUsers
                .filter((user) => user.email)
                .map((user) => user.email.trim().toLowerCase())
        );
    }

    get unmappedSlackUsers() {
        const federationIds = this.mappedFederationIds;
        return this.allSlackUsers.filter(
            (user) => !user.email || !federationIds.has(user.email.trim().toLowerCase())
        );
    }

    get unmappedSalesforceUsers() {
        const slackEmails = this.slackEmails;
        return this.salesforceUsers.filter((user) => {
            const federationId = user.federationIdentifier ? user.federationIdentifier.trim().toLowerCase() : '';
            return !federationId || !slackEmails.has(federationId);
        });
    }

    get canShowUnmappedUsers() {
        return (
            !this.isSlackUsersLoading &&
            !this.isSalesforceUsersLoading &&
            !this.slackUsersModalError &&
            !this.salesforceUsersModalError
        );
    }

    get slackUserOptions() {
        return this.unmappedSlackUsers.map((user) => ({
            label: this.slackUserOptionLabel(user),
            value: user.slackUserId
        }));
    }

    get showSlackUserDropdown() {
        return this.canShowUnmappedUsers && this.slackUserOptions.length > 0;
    }

    get showNoSlackUsers() {
        return this.canShowUnmappedUsers && this.slackUserOptions.length === 0;
    }

    get salesforceUserOptions() {
        return this.unmappedSalesforceUsers.map((user) => ({
            label: this.salesforceUserOptionLabel(user),
            value: user.id
        }));
    }

    get showSalesforceUserDropdown() {
        return this.canShowUnmappedUsers && this.salesforceUserOptions.length > 0;
    }

    get showNoSalesforceUsers() {
        return this.canShowUnmappedUsers && this.salesforceUserOptions.length === 0;
    }

    get isAddUsersDisabled() {
        if (this.isAddingUsers || !this.canShowUnmappedUsers) {
            return true;
        }
        return !this._userRows.some((row) => row.salesforceUserId && row.slackUserId);
    }

    get userRows() {
        return this._userRows.map((row, index) => ({
            ...row,
            isFirst: index === 0,
            showSalesforceDropdown: this.showSalesforceUserDropdown,
            showSlackDropdown: this.showSlackUserDropdown,
            showSalesforceSpinner:
                index === 0 &&
                (this.isSalesforceUsersLoading || this.isSlackUsersLoading) &&
                !this.salesforceUsersModalError &&
                !this.slackUsersModalError,
            showSlackSpinner:
                index === 0 &&
                (this.isSalesforceUsersLoading || this.isSlackUsersLoading) &&
                !this.salesforceUsersModalError &&
                !this.slackUsersModalError,
            showSalesforceError: index === 0 && Boolean(this.salesforceUsersModalError),
            showSlackError: index === 0 && Boolean(this.slackUsersModalError),
            showNoSalesforce: index === 0 && this.showNoSalesforceUsers,
            showNoSlack: index === 0 && this.showNoSlackUsers
        }));
    }

    handleAddUser() {
        this.isAddModalOpen = true;
        this._nextUserRowId = 0;
        this._userRows = [this.createUserRow()];
        this.slackUsersModalError = undefined;
        this.salesforceUsersModalError = undefined;
        track(SOURCE, 'Add User Opened');
        this.loadAllSlackUsers();
        this.loadSalesforceUsers();
    }

    handleAddAnotherUser() {
        this._userRows = [...this._userRows, this.createUserRow()];
        track(SOURCE, 'Add Another User');
    }

    async handleAddUsers() {
        const mappings = [];
        for (const row of this._userRows) {
            const hasSalesforceUser = Boolean(row.salesforceUserId);
            const hasSlackUser = Boolean(row.slackUserId);
            if (!hasSalesforceUser && !hasSlackUser) {
                continue;
            }
            if (!hasSalesforceUser || !hasSlackUser) {
                this.showToast(
                    'Select both users',
                    'Each row needs a Salesforce user and a Slack user.',
                    'error'
                );
                return;
            }
            mappings.push({
                salesforceUserId: row.salesforceUserId,
                slackUserId: row.slackUserId
            });
        }
        if (mappings.length === 0) {
            return;
        }

        this.isAddingUsers = true;
        const startedAt = Date.now();
        try {
            await addUsers({ mappings });
            track(SOURCE, 'Add Users Resolved', {
                outcome: 'success',
                user_count: String(mappings.length),
                duration_ms: Date.now() - startedAt
            });
            this.showToast('Users added', 'Federation Ids now match the selected Slack emails.', 'success');
            this.handleCloseAddModal();
            await this.loadUsers();
        } catch (err) {
            track(SOURCE, 'Add Users Resolved', {
                outcome: 'error',
                error_code: 'add_users_failed',
                duration_ms: Date.now() - startedAt
            });
            this.showToast(
                'Could not add users',
                err?.body?.message || err?.message || 'The Federation Id update failed.',
                'error'
            );
        } finally {
            this.isAddingUsers = false;
        }
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    createUserRow() {
        this._nextUserRowId += 1;
        return {
            key: `user-row-${this._nextUserRowId}`,
            salesforceUserId: '',
            slackUserId: ''
        };
    }

    handleCloseAddModal() {
        this.isAddModalOpen = false;
        this._slackUsersRequest += 1;
        this._salesforceUsersRequest += 1;
    }

    handleSlackUserChange(event) {
        this.updateUserRow(this.rowKeyFromEvent(event), 'slackUserId', event.detail.value);
    }

    handleSalesforceUserChange(event) {
        this.updateUserRow(this.rowKeyFromEvent(event), 'salesforceUserId', event.detail.value);
    }

    rowKeyFromEvent(event) {
        return event.currentTarget?.dataset?.rowKey || event.target?.dataset?.rowKey || event.target?.name;
    }

    updateUserRow(rowKey, fieldName, value) {
        if (!rowKey) {
            return;
        }
        this._userRows = this._userRows.map((row) =>
            row.key === rowKey ? { ...row, [fieldName]: value } : row
        );
    }

    async loadAllSlackUsers() {
        const requestId = ++this._slackUsersRequest;
        this.isSlackUsersLoading = true;
        this.slackUsersModalError = undefined;
        try {
            const users = await getAllSlackUsers();
            if (requestId !== this._slackUsersRequest) {
                return;
            }
            this.allSlackUsers = users ?? [];
        } catch (err) {
            if (requestId !== this._slackUsersRequest) {
                return;
            }
            this.allSlackUsers = [];
            this.slackUsersModalError =
                err?.body?.message || err?.message || 'Could not load Slack users.';
        } finally {
            if (requestId === this._slackUsersRequest) {
                this.isSlackUsersLoading = false;
            }
        }
    }

    async loadSalesforceUsers() {
        const requestId = ++this._salesforceUsersRequest;
        this.isSalesforceUsersLoading = true;
        this.salesforceUsersModalError = undefined;
        try {
            const users = await getSalesforceUsers();
            if (requestId !== this._salesforceUsersRequest) {
                return;
            }
            this.salesforceUsers = users ?? [];
        } catch (err) {
            if (requestId !== this._salesforceUsersRequest) {
                return;
            }
            this.salesforceUsers = [];
            this.salesforceUsersModalError =
                err?.body?.message || err?.message || 'Could not load Salesforce users.';
        } finally {
            if (requestId === this._salesforceUsersRequest) {
                this.isSalesforceUsersLoading = false;
            }
        }
    }

    salesforceUserOptionLabel(user) {
        const name = user.name || user.username || user.email || 'Salesforce user';
        const detail = user.email || user.username || '';
        const inactive = user.isActive === false ? 'Inactive' : '';
        const extras = [detail, inactive].filter(
            (part) => part && part.toLowerCase() !== name.toLowerCase()
        );
        if (extras.length === 0) {
            return name;
        }
        return `${name} (${extras.join(', ')})`;
    }

    slackUserOptionLabel(user) {
        const name = this.formatPersonName(
            user.displayName || user.slackUserName || user.email || 'Slack user'
        );
        const detail = user.email || (user.slackUserName ? `@${user.slackUserName}` : '');
        if (!detail || detail.toLowerCase() === name.toLowerCase()) {
            return name;
        }
        return `${name} (${detail})`;
    }

    /**
     * Turns a Slack-style first_last value into a name, e.g. jane_doe -> Jane Doe.
     * Leaves values without an underscore unchanged.
     */
    formatPersonName(value) {
        if (!value || value.includes('@') || !value.includes('_')) {
            return value;
        }
        const parts = value
            .split('_')
            .filter((part) => part.length > 0)
            .map((part) => part.charAt(0).toUpperCase() + part.slice(1).toLowerCase());
        return parts.length > 0 ? parts.join(' ') : value;
    }

    handleAddModalKeydown(event) {
        if (event.key === 'Escape') {
            this.handleCloseAddModal();
        }
    }

    handleSearchChange(event) {
        // 
        this.searchTerm = event.target.value ?? '';

        clearTimeout(this._searchTrackTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._searchTrackTimer = setTimeout(() => {
            const term = this.searchTerm.trim();
            track(SOURCE, 'Users Searched', {
                has_term: term.length > 0,
                term_length: term.length,
                result_count: this.visibleUsers.length
            });
        }, SEARCH_TRACK_DEBOUNCE_MS);
    }

    async handleLoginAs(event) {
        const slackUserName = event.currentTarget?.dataset?.slackUserName;
        if (!slackUserName) return;
        if (this.loginInFlight.has(slackUserName)) return;

        this.loginInFlight.add(slackUserName);
        // re-clicks don't inflate the count
        track(SOURCE, 'Login As Started');
        const startedAt = Date.now();
        try {
            const link = await getUserMagicLink({ slackUserName });
            track(SOURCE, 'Login As Resolved', {
                outcome: 'success',
                duration_ms: Date.now() - startedAt
            });
            window.open(link, '_blank', 'noopener,noreferrer');
        } catch (err) {
            track(SOURCE, 'Login As Resolved', {
                outcome: 'error',
                error_code: 'magic_link_failed',
                duration_ms: Date.now() - startedAt
            });

            const message =
                err?.body?.message || err?.message || 'Could not generate Slack magic login link.';
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Login failed',
                    message,
                    variant: 'error'
                })
            );
        } finally {
            this.loginInFlight.delete(slackUserName);
        }
    }

}