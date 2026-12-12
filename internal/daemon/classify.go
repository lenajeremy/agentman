package daemon

import (
	"path"
	"strings"

	"github.com/lenajeremy/agentman/internal/protocol"
)

var generatedExactNames = map[string]bool{
	"package-lock.json":        true,
	"pnpm-lock.yaml":           true,
	"yarn.lock":                true,
	"bun.lock":                 true,
	"bun.lockb":                true,
	"cargo.lock":               true,
	"gemfile.lock":             true,
	"poetry.lock":              true,
	"uv.lock":                  true,
	"composer.lock":            true,
	"go.sum":                   true,
	"podfile.lock":             true,
	"package.resolved":         true,
	"flake.lock":               true,
	"shrinkwrap.json":          true,
	"project.pbxproj":          true,
	"contents.xcworkspacedata": true,
}

var generatedSuffixes = []string{
	".pb.go",
	"_pb2.py",
	"_pb.ts",
	"_pb.js",
	"_gen.go",
	".gen.go",
	".gen.ts",
	".gen.tsx",
	".gen.js",
	".generated.go",
	".generated.ts",
	".generated.tsx",
	".generated.js",
	".generated.swift",
	".g.dart",
	".freezed.dart",
	".snap",
	".min.js",
	".min.css",
	".js.map",
	".css.map",
	".lock",
	".lockb",
}

var generatedDirs = map[string]bool{
	"generated":     true,
	"__generated__": true,
	"__snapshots__": true,
	"snapshots":     true,
	"dist":          true,
	"build":         true,
	".next":         true,
	"vendor":        true,
	"fixtures":      true,
	"__fixtures__":  true,
}

var testDirs = map[string]bool{
	"test":        true,
	"tests":       true,
	"__tests__":   true,
	"__mocks__":   true,
	"testdata":    true,
	"e2e":         true,
	"cypress":     true,
	"playwright":  true,
	"integration": true,
}

var testSuffixes = []string{
	"_test.go",
	"_test.py",
	"_test.rs",
	"_test.rb",
	"_spec.rb",
	"tests.swift",
	"test.swift",
	"tests.kt",
	"test.kt",
	"tests.java",
	"test.java",
	".test.ts",
	".test.tsx",
	".test.js",
	".test.jsx",
	".test.mjs",
	".test.cjs",
	".spec.ts",
	".spec.tsx",
	".spec.js",
	".spec.jsx",
	".spec.mjs",
	".spec.cjs",
	".cy.ts",
	".cy.js",
}

// classifyChangePath categorizes a workspace-relative path deterministically
// into "code", "tests", or "generated" so Guided Review and the Diff tab can
// focus on hand-written production code while keeping tests and generated
// files one click away.
func classifyChangePath(rel string) string {
	cleaned := strings.TrimPrefix(path.Clean(strings.ReplaceAll(rel, "\\", "/")), "./")
	lower := strings.ToLower(cleaned)
	base := path.Base(lower)
	parts := strings.Split(lower, "/")

	if generatedExactNames[base] {
		return protocol.ChangeCategoryGenerated
	}
	for _, suffix := range generatedSuffixes {
		if strings.HasSuffix(base, suffix) {
			return protocol.ChangeCategoryGenerated
		}
	}
	if (strings.Contains(base, "fixture") || strings.Contains(base, "snapshot")) &&
		(strings.HasSuffix(base, ".json") || strings.HasSuffix(base, ".yaml") || strings.HasSuffix(base, ".yml")) {
		return protocol.ChangeCategoryGenerated
	}
	for _, seg := range parts[:max(0, len(parts)-1)] {
		if generatedDirs[seg] {
			return protocol.ChangeCategoryGenerated
		}
	}

	if strings.HasPrefix(base, "test_") && strings.HasSuffix(base, ".py") {
		return protocol.ChangeCategoryTests
	}
	for _, suffix := range testSuffixes {
		if strings.HasSuffix(base, suffix) {
			return protocol.ChangeCategoryTests
		}
	}
	for _, seg := range parts[:max(0, len(parts)-1)] {
		if testDirs[seg] || strings.HasSuffix(seg, "tests") || strings.HasSuffix(seg, "uitests") {
			return protocol.ChangeCategoryTests
		}
	}

	return protocol.ChangeCategoryCode
}
