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
	if err := validateSSHAddress(profile.Address); err != nil {
		return nil, err
	}
	args := appendSSHProfileDestination([]string{"-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=5"}, profile)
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
		args = appendSSHProfileOption(args, key, value)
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
	args = appendSSHKnownHosts(args, options.UserKnownHostsFile)
	option("LogLevel", options.LogLevel)
	return append(args, profile.Address), nil
}

func validateSSHAddress(address string) error {
	if address == "" || sshTrimSpace(address) != address || strings.HasPrefix(address, "-") || strings.ContainsRune(address, 0) {
		return errors.New("invalid_ssh_address")
	}
	return nil
}

func appendSSHProfileDestination(args []string, profile sshProfile) []string {
	if profile.Username != nil {
		args = append(args, "-l", *profile.Username)
	}
	if profile.Port != nil {
		args = append(args, "-p", strconv.Itoa(int(*profile.Port)))
	}
	for _, file := range profile.IdentityFiles {
		args = append(args, "-i", string(file))
	}
	return args
}

func appendSSHProfileOption(args []string, key string, value *string) []string {
	if value != nil {
		return append(args, "-o", key+"="+*value)
	}
	return args
}

func appendSSHKnownHosts(args []string, path *string) []string {
	if path == nil {
		return args
	}
	value := *path
	if strings.ContainsFunc(value, func(r rune) bool { return unicode.IsSpace(r) || r == '"' || r == '\'' || r == '\\' }) {
		value = sshConfigQuote(value)
	}
	return append(args, "-o", "UserKnownHostsFile="+value)
}

func sshConfigQuote(value string) string {
	return "\"" + strings.NewReplacer("\\", "\\\\", "\"", "\\\"").Replace(value) + "\""
}
