package remotetool

import "regexp"

const TmuxNotificationMethod = "tool.tmux.notification"
const TmuxNotificationCoverageMethod = "tool.tmux.notification_coverage"
const TmuxNotificationPrefix = "tmux-notification-"
const TmuxNotificationCoveragePrefix = "tmux-coverage-"

type TmuxNotification struct {
	Method       string         `json:"method"`
	Address      SessionAddress `json:"address"`
	OccurrenceID string         `json:"occurrenceID"`
	TmuxPaneID   string         `json:"tmuxPaneID"`
	Title        string         `json:"title"`
	Body         string         `json:"body"`
	Active       bool           `json:"active"`
}

type TmuxNotificationCoverage struct {
	Method  string         `json:"method"`
	Address SessionAddress `json:"address"`
	Covered bool           `json:"covered"`
}

var notificationID = regexp.MustCompile(`^[A-Z2-7]{26}$`)

func (n TmuxNotification) Valid() bool {
	return n.Method == TmuxNotificationMethod && validSession(n.Address) &&
		notificationID.MatchString(n.OccurrenceID) && validID(n.TmuxPaneID, '%') &&
		len(n.Title)+len(n.Body) <= 4096 && (n.Title != "" || n.Body != "")
}
