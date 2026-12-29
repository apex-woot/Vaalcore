// Helpers for replacing Objective-C methods in the game's Metal objects.
#pragma once
#import <objc/runtime.h>
#include <stdbool.h>

// Put on every hook of a Metal new… method and on the typedef of its original: those methods return +1 objects.
#define BOOST_RETAINED __attribute__((ns_returns_retained))

// Replaces the instance method sel of class c with replacement and returns the original implementation. If c has no
// such method, logs "boost: no <sel> on <class>" and returns NULL (nothing is changed).
// Before the replacement goes in, the original is stored into *orig with a release store, so a hook running on
// another thread the moment it is published already finds the original (read it with an acquire load). *orig is left
// untouched when the method is missing.
IMP boost_swap(Class c, SEL sel, IMP replacement, IMP *orig);

// True if class c has the instance method sel; else logs "boost: no <sel> on <class>" (as boost_swap does) and returns
// false. For parts that need several hooks: check them all before swapping any, so a part is in whole or not at all.
bool boost_has(Class c, SEL sel);
