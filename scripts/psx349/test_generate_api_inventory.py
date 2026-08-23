#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

import importlib.util
import pathlib
import sys
import unittest

MODULE_PATH = pathlib.Path(__file__).with_name("generate_api_inventory.py")
SPEC = importlib.util.spec_from_file_location("psx349_api_inventory", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


class FailClosedPolicyTests(unittest.TestCase):
    def test_every_allowlisted_symbol_is_exact_and_unique(self):
        self.assertEqual(len(MODULE.DECISIONS), 126)
        self.assertNotIn("CF", MODULE.DECISIONS)
        self.assertNotIn("objc_", MODULE.DECISIONS)

    def test_fabricated_cf_and_objc_write_probes_fail(self):
        probes = {
            "CFPreferencesSetAppValue",
            "CFPreferencesSynchronize",
            "CFSecretPrivateWriteProbe",
            "objc_msgSendPrivateWriteProbe",
            "OBJC_CLASS_$_NSPrivateWriteProbe",
            "IOConnectCallStructMethod",
            "SMCWriteKey",
        }
        for probe in probes:
            with self.subTest(probe=probe):
                self.assertIsNone(MODULE.classify_symbol(probe))

    def test_new_symbol_makes_inventory_undetermined(self):
        observed = set(MODULE.DECISIONS)
        observed.add("CFSecretPrivateWriteProbe")
        unknown, missing = MODULE.audit_symbol_set(observed)
        self.assertEqual(unknown, {"CFSecretPrivateWriteProbe"})
        self.assertFalse(missing)

    def test_missing_symbol_fails_exact_reconciliation(self):
        observed = set(MODULE.DECISIONS)
        observed.remove("CFRelease")
        unknown, missing = MODULE.audit_symbol_set(observed)
        self.assertFalse(unknown)
        self.assertEqual(missing, {"CFRelease"})

    def test_every_private_surface_requires_r3_policy(self):
        for symbol, decision in MODULE.DECISIONS.items():
            if decision.classification == "PRIVATE":
                with self.subTest(symbol=symbol):
                    self.assertEqual(decision.policy_decision, "REQUIRES_R3_POLICY")


if __name__ == "__main__":
    unittest.main()
