package parser

import "testing"

func TestStripAgentmanWrappers(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want string
	}{
		{
			name: "plain prompt untouched",
			in:   "Fix the OAuth refresh race",
			want: "Fix the OAuth refresh race",
		},
		{
			name: "complete handoff preamble",
			in:   "<agentman-handoff from=\"claude\" to=\"antigravity\" mode=\"full\">\nCarried context\n</agentman-handoff>\n\nhey dude",
			want: "hey dude",
		},
		{
			name: "truncated handoff preamble from pane queue",
			in:   "<agentman-handoff from=\"claude\" to=\"antigravity\" mode=\"delta\">You (Antigravity) are…",
			want: "",
		},
		{
			name: "handoff plus referenced context",
			in: "<agentman-handoff from=\"claude\" to=\"codex\" mode=\"side\">\nSide chat context\n</agentman-handoff>\n\n" +
				"Check PR #237\n\n" +
				"<referenced_context>\nAttached context from Agentman mentions:\n<pull_request number=\"237\" title=\"Handoff\" state=\"OPEN\">\nbody\n</pull_request>\n</referenced_context>",
			want: "Check PR #237",
		},
		{
			name: "truncated referenced context",
			in:   "Check PR #237\n\n<referenced_context>\nAttached context from Agentman mentions:\n<pull_request number=\"237\"",
			want: "Check PR #237",
		},
		{
			name: "casual mention of tag in prose stays intact",
			in:   "What does <referenced_context> mean?",
			want: "What does <referenced_context> mean?",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := StripAgentmanWrappers(tc.in); got != tc.want {
				t.Fatalf("StripAgentmanWrappers(%q) = %q, want %q", tc.in, got, tc.want)
			}
		})
	}
}
