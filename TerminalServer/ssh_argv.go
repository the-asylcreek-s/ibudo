package main

import (
	"errors"
	"strconv"
	"strings"
	"unicode"
)

// This is the owner's launch snapshot. No viewer-supplied executable, argv, or
// environment is accepted by the managed connection service.
func sshProfileArguments(profile sshProfile) ([]string, error) {
	if profile.Address == "" || sshTrimSpace(profile.Address) != profile.Address || strings.HasPrefix(profile.Address, "-") || strings.ContainsRune(profile.Address, 0) {
		return nil, errors.New("invalid_ssh_address")
	}
	args := []string{"-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=5"}
	if profile.Username != nil {
		args = append(args, "-l", *profile.Username)
	}
	if profile.Port != nil {
		args = append(args, "-p", strconv.Itoa(int(*profile.Port)))
	}
	for _, file := range profile.IdentityFiles {
		args = append(args, "-i", string(file))
	}
	locale := false
	for _, entry := range profile.Options.SetEnv {
		if entry.Name == "LC_ALL" || entry.Name == "LC_CTYPE" || entry.Name == "LANG" {
			locale = true
		}
	}
	if !locale {
		args = append(args, "-o", "SendEnv=LC_CTYPE")
	}
	option := func(key string, value *string) {
		if value != nil {
			args = append(args, "-o", key+"="+*value)
		}
	}
	options := profile.Options
	option("IdentitiesOnly", options.IdentitiesOnly)
	option("AddKeysToAgent", options.AddKeysToAgent)
	assignments := []string{}
	for _, entry := range options.SetEnv {
		if entry.Name == "IBUDO_REMOTE_CWD_CHANNEL" {
			continue
		}
		assignments = append(assignments, sshConfigQuote(entry.Name+"="+entry.Value))
	}
	if len(assignments) > 0 {
		args = append(args, "-o", "SetEnv="+strings.Join(assignments, " "))
	}
	option("PermitLocalCommand", options.PermitLocalCommand)
	option("LocalCommand", options.LocalCommand)
	option("ProxyCommand", options.ProxyCommand)
	if options.ConnectTimeout != nil {
		args = append(args, "-o", "ConnectTimeout="+strconv.Itoa(int(*options.ConnectTimeout)))
	}
	option("StrictHostKeyChecking", options.StrictHostKeyChecking)
	if options.UserKnownHostsFile != nil {
		value := *options.UserKnownHostsFile
		if strings.ContainsFunc(value, func(r rune) bool { return unicode.IsSpace(r) || r == '"' || r == '\'' || r == '\\' }) {
			value = sshConfigQuote(value)
		}
		args = append(args, "-o", "UserKnownHostsFile="+value)
	}
	option("LogLevel", options.LogLevel)
	return append(args, profile.Address), nil
}

func sshConfigQuote(value string) string {
	return "\"" + strings.NewReplacer("\\", "\\\\", "\"", "\\\"").Replace(value) + "\""
}
