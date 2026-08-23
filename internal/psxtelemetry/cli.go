// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
	"time"
)

const (
	ExitOK          = 0
	ExitRuntime     = 1
	ExitUsage       = 2
	ExitInterrupted = 130

	minCount      = 1
	maxCount      = 10000
	minIntervalMS = 100
	maxIntervalMS = 60000
)

var (
	Version      = "dev"
	SourceCommit = "UNSET"
	SourceTree   = "UNSET"
)

type CLIConfig struct {
	Count      int
	IntervalMS int
	Format     string
	Version    bool
}

type SessionFactory func() (NativeSession, error)

type Clock interface {
	Now() time.Time
}

type SystemClock struct{}

func (SystemClock) Now() time.Time { return time.Now() }

type Sampler interface {
	Collect(context.Context, time.Duration) (RawMetrics, error)
}

func Main(ctx context.Context, args []string, stdout, stderr io.Writer, factory SessionFactory) int {
	config, err := ParseCLI(args)
	if err != nil {
		fmt.Fprintf(stderr, "error: %s\n", err)
		return ExitUsage
	}
	if config.Version {
		fmt.Fprintf(stdout, "mactop-psx-telemetry %s source_commit=%s source_tree=%s\n", Version, SourceCommit, SourceTree)
		return ExitOK
	}

	session, err := factory()
	if err != nil {
		fmt.Fprintln(stderr, "error: native source initialization failed")
		return ExitRuntime
	}
	collector := NewCollector(session, TimerWaiter{})
	defer collector.Close()

	if err := Stream(ctx, config, stdout, collector, SystemClock{}); err != nil {
		if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
			fmt.Fprintln(stderr, "error: interrupted")
			return ExitInterrupted
		}
		fmt.Fprintln(stderr, "error: sampling failed")
		return ExitRuntime
	}
	return ExitOK
}

func ParseCLI(args []string) (CLIConfig, error) {
	var config CLIConfig
	seen := make(map[string]bool, 4)

	for index := 0; index < len(args); index++ {
		token := args[index]
		if !strings.HasPrefix(token, "--") || token == "--" {
			return CLIConfig{}, errors.New("unexpected positional argument")
		}

		name, value, hasInlineValue := strings.Cut(token, "=")
		switch name {
		case "--version":
			if hasInlineValue || seen[name] {
				return CLIConfig{}, errors.New("invalid --version usage")
			}
			seen[name] = true
			config.Version = true
		case "--count", "--interval-ms", "--format":
			if seen[name] {
				return CLIConfig{}, fmt.Errorf("duplicate %s", name)
			}
			seen[name] = true
			if !hasInlineValue {
				index++
				if index >= len(args) || strings.HasPrefix(args[index], "--") {
					return CLIConfig{}, fmt.Errorf("missing value for %s", name)
				}
				value = args[index]
			}
			if value == "" {
				return CLIConfig{}, fmt.Errorf("missing value for %s", name)
			}
			switch name {
			case "--count":
				parsed, parseErr := strconv.Atoi(value)
				if parseErr != nil || parsed < minCount || parsed > maxCount {
					return CLIConfig{}, fmt.Errorf("--count must be %d..%d", minCount, maxCount)
				}
				config.Count = parsed
			case "--interval-ms":
				parsed, parseErr := strconv.Atoi(value)
				if parseErr != nil || parsed < minIntervalMS || parsed > maxIntervalMS {
					return CLIConfig{}, fmt.Errorf("--interval-ms must be %d..%d", minIntervalMS, maxIntervalMS)
				}
				config.IntervalMS = parsed
			case "--format":
				if value != "jsonl" {
					return CLIConfig{}, errors.New("--format must be jsonl")
				}
				config.Format = value
			}
		default:
			return CLIConfig{}, errors.New("unknown flag")
		}
	}

	if config.Version {
		if len(seen) != 1 {
			return CLIConfig{}, errors.New("--version must be used alone")
		}
		return config, nil
	}
	if !seen["--count"] || !seen["--interval-ms"] || !seen["--format"] {
		return CLIConfig{}, errors.New("--count, --interval-ms, and --format are required")
	}
	return config, nil
}

func Stream(ctx context.Context, config CLIConfig, stdout io.Writer, sampler Sampler, clock Clock) error {
	encoder := json.NewEncoder(stdout)
	encoder.SetEscapeHTML(false)
	interval := time.Duration(config.IntervalMS) * time.Millisecond
	var firstTimestamp time.Time

	for index := 1; index <= config.Count; index++ {
		raw, err := sampler.Collect(ctx, interval)
		if err != nil {
			return err
		}
		now := clock.Now()
		if index == 1 {
			firstTimestamp = now
		}
		sample := NewTelemetrySample(index, now, now.Sub(firstTimestamp), raw)
		if err := encoder.Encode(sample); err != nil {
			return err
		}
	}
	return nil
}
