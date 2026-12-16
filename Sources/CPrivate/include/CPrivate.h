// Private SkyLight / HIServices declarations.
// All of these are read-only or harmless and work with SIP enabled.
#pragma once

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ApplicationServices/ApplicationServices.h>

typedef int32_t CGSConnectionID;
typedef uint64_t CGSSpaceID;

// kCGSAllSpacesMask
#define SK_ALL_SPACES_MASK 0x7

CGSConnectionID CGSMainConnectionID(void);

// Array of { "Display Identifier": uuid | "Main", "Spaces": [{ManagedSpaceID, type, uuid}], "Current Space": {...} }
CF_RETURNS_RETAINED CFArrayRef CGSCopyManagedDisplaySpaces(CGSConnectionID cid);

// Space IDs containing each window (CFNumber window ids in, CFNumber space ids out).
CF_RETURNS_RETAINED CFArrayRef CGSCopySpacesForWindows(CGSConnectionID cid, int mask, CFArrayRef windowIDs);

CGSSpaceID CGSManagedDisplayGetCurrentSpace(CGSConnectionID cid, CFStringRef displayUUID);

// AX element -> CGWindowID
AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *outWindow);

// Builds an AX element for a window that lives on another Space (AltTab technique).
CF_RETURNS_RETAINED AXUIElementRef _AXUIElementCreateWithRemoteToken(CFDataRef token);
