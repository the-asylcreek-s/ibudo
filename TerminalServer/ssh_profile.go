package main

// These wire values match the native SSHProfile Codable contracts. Dates use
// Foundation's reference epoch; persisted SQLite timestamps remain Unix seconds.
type sshProfile struct {
	ID                         string               `json:"id"`
	Revision                   uint64               `json:"profileRevision"`
	DisplayName                string               `json:"displayName"`
	Address                    string               `json:"address"`
	Username                   *string              `json:"username,omitempty"`
	Port                       *uint16              `json:"port,omitempty"`
	AuthenticationMode         string               `json:"authenticationMode"`
	IdentityFiles              []sshIdentityFile    `json:"identityFileReferences"`
	Options                    sshProfileOptions    `json:"supportedOptions"`
	CredentialLinks            []sshCredentialLink  `json:"credentialLinks"`
	Tags                       []string             `json:"tags"`
	Favorite                   bool                 `json:"isFavorite"`
	Provenance                 *sshSourceProvenance `json:"sourceProvenance,omitempty"`
	CreatedAt                  float64              `json:"createdAt"`
	UpdatedAt                  float64              `json:"updatedAt"`
	LastSuccessfulConnectionAt *float64             `json:"lastSuccessfulConnectionAt,omitempty"`
	LastLaunchAttemptAt        *float64             `json:"lastLaunchAttemptAt,omitempty"`
}

type sshIdentityFile string
type sshEnvironmentAssignment struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}
type sshCredentialID struct {
	RawValue string `json:"rawValue"`
}
type sshCredentialLink struct {
	Purpose      string          `json:"purpose"`
	CredentialID sshCredentialID `json:"credentialID"`
}
type sshProfileOptions struct {
	IdentitiesOnly        *string                    `json:"identitiesOnly,omitempty"`
	AddKeysToAgent        *string                    `json:"addKeysToAgent,omitempty"`
	SetEnv                []sshEnvironmentAssignment `json:"setEnv"`
	PermitLocalCommand    *string                    `json:"permitLocalCommand,omitempty"`
	LocalCommand          *string                    `json:"localCommand,omitempty"`
	ProxyCommand          *string                    `json:"proxyCommand,omitempty"`
	ConnectTimeout        *uint32                    `json:"connectTimeout,omitempty"`
	StrictHostKeyChecking *string                    `json:"strictHostKeyChecking,omitempty"`
	UserKnownHostsFile    *string                    `json:"userKnownHostsFile,omitempty"`
	LogLevel              *string                    `json:"logLevel,omitempty"`
}
type sshSourceSpan struct {
	SourceID  string `json:"sourceID"`
	StartLine int64  `json:"startLine"`
	EndLine   int64  `json:"endLine"`
}
type sshSourceProvenance struct {
	SourceID          string          `json:"sourceID"`
	HostSelector      string          `json:"hostSelector"`
	Declaration       sshSourceSpan   `json:"declaration"`
	ContributingSpans []sshSourceSpan `json:"contributingSpans"`
	SourceKind        string          `json:"sourceKind"`
	ImporterVersion   int64           `json:"importerVersion"`
}
