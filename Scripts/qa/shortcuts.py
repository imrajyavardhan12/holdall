#!/usr/bin/env python3
"""Writes signed shortcuts that call Holdall's Shortcuts actions (ADR 0018), for end-to-end checks.

    Scripts/qa/shortcuts.py io.github.imrajyavardhan12.Holdall.qasigned .build/qa/shortcuts

Open each file once and choose Add Shortcut. Then `shortcuts run "Holdall QA New" </dev/null`, and
`shortcuts run "Holdall QA Add" -i <file or ->`. With no `-i` it waits on standard input if that is open, hence `/dev/null`. They call the build with that bundle ID (`make
qa-signed`). Show Pinned Shelf and adding to a pinned shelf take a shelf chosen in Shortcuts, so they aren't here.
"""
import os
import plistlib
import subprocess
import sys
import tempfile


def action(bundle_id, intent, parameters=None):
    values = {
        "AppIntentDescriptor": {
            "BundleIdentifier": bundle_id,
            "Name": "HoldallDebug",
            "TeamIdentifier": "",
            "AppIntentIdentifier": intent,
        }
    }
    values.update(parameters or {})
    return {"WFWorkflowActionIdentifier": f"{bundle_id}.{intent}", "WFWorkflowActionParameters": values}


def workflow(actions):
    return {
        "WFWorkflowActions": actions,
        "WFWorkflowClientVersion": "2605.0.5",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 4282601983, "WFWorkflowIconGlyphNumber": 59511},
        "WFWorkflowInputContentItemClasses": ["WFGenericFileContentItem", "WFStringContentItem", "WFURLContentItem"],
        "WFWorkflowTypes": [],
        "WFWorkflowImportQuestions": [],
        "WFWorkflowHasShortcutInputVariables": True,
    }


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    bundle_id, folder = sys.argv[1:]
    os.makedirs(folder, exist_ok=True)

    shortcut_input = {"Value": {"Type": "ExtensionInput"}, "WFSerializationType": "WFTextTokenAttachment"}
    link_output = "11111111-2222-4333-8444-555555555555"
    link = {
        "WFWorkflowActionIdentifier": "is.workflow.actions.url",
        "WFWorkflowActionParameters": {"UUID": link_output, "WFURLActionURL": "https://example.com"},
    }
    link_value = {
        "Value": {"OutputUUID": link_output, "OutputName": "URL", "Type": "ActionOutput"},
        "WFSerializationType": "WFTextTokenAttachment",
    }
    shortcuts = {
        "Holdall QA New": [action(bundle_id, "NewShelfIntent")],
        "Holdall QA Add": [action(bundle_id, "AddToShelfIntent", {"items": shortcut_input})],
        "Holdall QA Add Links": [link, action(bundle_id, "AddLinksToShelfIntent", {"links": link_value})],
        "Holdall QA Reopen": [action(bundle_id, "ReopenLastShelfIntent")],
        "Holdall QA Close All": [action(bundle_id, "CloseAllShelvesIntent")],
    }
    with tempfile.TemporaryDirectory() as unsigned_folder:
        for name, actions in shortcuts.items():
            unsigned = os.path.join(unsigned_folder, f"{name}.shortcut")
            with open(unsigned, "wb") as output:
                plistlib.dump(workflow(actions), output, fmt=plistlib.FMT_BINARY)
            signed = os.path.join(folder, f"{name}.shortcut")
            subprocess.run(["shortcuts", "sign", "-m", "anyone", "-i", unsigned, "-o", signed], check=True)
            print(signed)


if __name__ == "__main__":
    main()
