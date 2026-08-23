// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

//go:build !darwin || !cgo

package psxtelemetry

import "errors"

func NewNativeSession() (NativeSession, error) {
	return nil, errors.New("native source unavailable on this build")
}
