#!/usr/bin/env python3
"""Builds the shortcut that comes with the app, and signs it so an iPhone will accept it.

    python3 build.py            build and sign it into the app (needs a Mac)
    python3 build.py --unsigned write the unsigned file only

iOS 27 starts it when the app posts a notification. Each run does one request:
    1. Read the one-time code from the notification, and trade it with the app for the request.
    2. Do what the request says. work() below is the part to change when building your own.
    3. Hand the answer back to the app.

It only ever talks to the app on the same phone. Without a code the app is waiting for, it does nothing.
"""
import os
import plistlib
import subprocess
import sys
import time
import uuid

NAME = "iMessage Relay"  # must match Product.shortcut in the app
APP = "dev.imessagerelay.app"
PORT = 8765  # must match Product.port in the app
HERE = os.path.dirname(os.path.abspath(__file__))
OBJ = "\ufffc"  # stands in for a variable inside text
IS = 4
LIMIT = 100  # must match Product.readLimit in the app


def action(ident, **params):
    if not ident.startswith("com."):
        ident = "is.workflow.actions." + ident
    return {"WFWorkflowActionIdentifier": ident, "WFWorkflowActionParameters": {"UUID": str(uuid.uuid4()).upper(), **params}}


def out(a, name):
    return {"OutputUUID": a["WFWorkflowActionParameters"]["UUID"], "Type": "ActionOutput", "OutputName": name}


def var(name, *props, iso=False):
    ref = {"Type": "Variable", "VariableName": name}
    extras = [{"Type": "WFPropertyVariableAggrandizement", "PropertyName": p} for p in props]
    if iso:
        extras.append({"Type": "WFDateFormatVariableAggrandizement", "WFDateFormatStyle": "ISO 8601", "WFISO8601IncludeTime": True})
    if extras:
        ref["Aggrandizements"] = extras
    return ref


def text(*parts):
    s, spots = "", {}
    for p in parts:
        if isinstance(p, str):
            s += p
        else:
            spots["{%d, 1}" % len(s)] = p
            s += OBJ
    return {"Value": {"string": s, "attachmentsByRange": spots}, "WFSerializationType": "WFTextTokenString"}


def attach(ref):
    return {"Value": ref, "WFSerializationType": "WFTextTokenAttachment"}


def fields(**items):
    rows = [{"WFItemType": 0, "WFKey": text(k), "WFValue": v} for k, v in items.items()]
    return {"Value": {"WFDictionaryFieldValueItems": rows}, "WFSerializationType": "WFDictionaryFieldValue"}


def set_var(name, ref):
    return action("setvariable", WFVariableName=name, WFInput=attach(ref))


def block(kind, body, **start):
    group = str(uuid.uuid4()).upper()
    end = action(kind, GroupingIdentifier=group, WFControlFlowMode=2)
    return [action(kind, GroupingIdentifier=group, WFControlFlowMode=0, **start), *body, end]


def when(ref, condition, body, value=None):
    extra = {} if value is None else {"WFConditionalActionString": text(value)}
    return block("conditional", body, WFCondition=condition, WFInput={"Type": "Variable", "Variable": attach(ref)}, **extra)


def post(path, **body):
    return action("downloadurl", WFURL=f"http://127.0.0.1:{PORT}/shortcut/{path}", WFHTTPMethod="POST", WFHTTPBodyType="JSON", ShowHeaders=False, WFJSONValues=fields(**body))


def value(name, key):
    """Saves one value from the job into a variable. If stops the whole run unless it is given real text."""
    get = action("getvalueforkey", WFInput=attach(var("Job")), WFGetDictionaryValueType="Value", WFDictionaryKey=key)
    as_text = action("gettext", WFTextActionText=text(out(get, "Dictionary Value")))
    return [get, as_text, set_var(name, out(as_text, "Text"))]


def finish(answer):
    return post("finish", code=text(var("Code")), answer=text(answer))


def work():
    """What each kind of request does. Every branch ends by handing back an answer."""
    send = action("sendmessage", WFSendMessageContent=text(var("Text")), WFSendMessageActionRecipients=attach(var("To")), ShowWhenRun=False,
                  IntentAppDefinition={"BundleIdentifier": "com.apple.MobileSMS", "Name": "Messages", "TeamIdentifier": "0000000000"})

    since = action("detect.date", WFInput=attach(var("Start")))
    until = action("detect.date", WFInput=attach(var("End")))
    between = {"Operator": 1003, "Property": "date", "Removable": True,
               "Values": {"Unit": 4, "Date": attach(out(since, "Dates")), "AnotherDate": attach(out(until, "Dates"))}}
    find = action("com.apple.MobileSMS.MessageEntity",
                  AppIntentDescriptor={"ActionRequiresAppInstallation": True, "AppIntentIdentifier": "MessageEntity",
                                       "BundleIdentifier": "com.apple.MobileSMS", "Name": "Messages", "TeamIdentifier": "0000000000"},
                  WFContentItemSortProperty="date", WFContentItemSortOrder="Latest First", WFContentItemLimitEnabled=True, WFContentItemLimitNumber=LIMIT,
                  WFContentItemFilter={"Value": {"WFActionParameterFilterPrefix": 1, "WFContentPredicateBoundedDate": False,
                                                 "WFActionParameterFilterTemplates": [between]},
                                       "WFSerializationType": "WFContentPredicateTableTemplate"})
    sep, item = var("Sep"), "Repeat Item"
    record = action("gettext", WFTextActionText=text(sep, "D", var(item, "date", iso=True), sep, "S", var(item, "author"),
                                                     sep, "C", var(item, "conversation", "displayName"), sep, "T", var(item, "messageType"), sep, "B", var(item, "body")))
    each = block("repeat.each", [record], WFInput=attach(out(find, "Messages")))
    joined = action("text.combine", text=attach(out(each[-1], "Repeat Results")), WFTextSeparator="New Lines")

    return [
        *when(var("Kind"), IS, [*value("To", "to"), *value("Text", "text"), send, finish("")], "send"),
        *when(var("Kind"), IS, [*value("Start", "start"), *value("End", "end"), *value("Sep", "sep"), since, until, find, *each, joined,
                                finish(out(joined, "Combined Text"))], "read"),
    ]


def build():
    # The notification arrives as its title and body on separate lines. The body is the code.
    given = action("gettext", WFTextActionText=text({"Type": "ExtensionInput"}))
    split = action("text.split", text=attach(out(given, "Text")), WFTextSeparator="New Lines")
    last = action("getitemfromlist", WFInput=attach(out(split, "Split Text")), WFItemSpecifier="Last Item")
    code = action("gettext", WFTextActionText=text(out(last, "Item from List")))
    take = post("take", code=text(var("Code")))
    actions = [given, split, last, code, set_var("Code", out(code, "Text")), take, set_var("Job", out(take, "Contents of URL")), *value("Kind", "kind"), *work()]
    trigger = {
        "WFTriggerIdentifier": "WFNotificationTrigger", "WFTriggerUUID": str(uuid.uuid4()).upper(),
        "WFTriggerSerializedParameters": {
            "SelectedApps": {"BundleIdentifier": APP, "Name": NAME},
            "Conditions": {"WFSerializationType": "WFContentPredicateTableTemplate", "Value": {
                "WFActionParameterFilterPrefix": 1, "WFContentPredicateBoundedDate": False,
                "WFActionParameterFilterTemplates": [{"Operator": 0, "Property": "Title", "Removable": True, "Values": {"Title": "Relay request"}}]}}}}
    return {
        "WFWorkflowClientVersion": "5206.0.6.502", "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 4292093695, "WFWorkflowIconGlyphNumber": 59511},
        "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [], "WFWorkflowTypes": [], "WFWorkflowImportQuestions": [],
        "WFWorkflowHasShortcutInputVariables": True, "WFWorkflowHasOutputFallback": False,
        "WFWorkflowTriggers": [trigger], "WFWorkflowActions": actions,
    }


def main():
    raw = os.path.join(HERE, f"{NAME}.unsigned.shortcut")
    with open(raw, "wb") as f:
        plistlib.dump(build(), f, fmt=plistlib.FMT_BINARY)
    if "--unsigned" in sys.argv:
        return
    done = os.path.join(HERE, "..", "ios", "Relay", f"{NAME}.shortcut")  # the app hands it out from here
    for attempt in range(3):  # Apple's signing service fails now and then
        r = subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", raw, "--output", done + ".new"], capture_output=True, text=True)
        if not r.returncode and os.path.exists(done + ".new"):
            break
        time.sleep(2)
    else:
        sys.exit(f"Signing failed: {r.stderr.strip()}")
    os.replace(done + ".new", done)
    os.remove(raw)
    os.chmod(done, 0o644)
    print("Built", os.path.normpath(done))


if __name__ == "__main__":
    main()
