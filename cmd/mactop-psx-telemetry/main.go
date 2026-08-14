// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/metaspartan/mactop/v2/internal/psxtelemetry"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	exitCode := psxtelemetry.Main(ctx, os.Args[1:], os.Stdout, os.Stderr, psxtelemetry.NewNativeSession)
	stop()
	os.Exit(exitCode)
}
