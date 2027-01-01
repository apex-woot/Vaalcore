// settings.json reading: defaults, one key at a time, and bad input.
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "settings.h"

static int failures;
#define CHECK(c) do { if (!(c)) { printf("  FAIL %s:%d %s\n", __FILE__, __LINE__, #c); failures++; } } while (0)

static boost_settings_t read_text(NSString *text) {
    NSString *p = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"boost-settings-test-%@.json", NSUUID.UUID.UUIDString]];
    [text writeToFile:p atomically:NO encoding:NSUTF8StringEncoding error:nil];
    boost_settings_t s = boost_settings_read(p.fileSystemRepresentation);
    [NSFileManager.defaultManager removeItemAtPath:p error:nil];
    return s;
}
static bool defaults(boost_settings_t s) { return s.enabled && s.concurrent_compute && s.notch && s.small_passes && s.merge_passes && s.trim_memory && !s.layer_scaling; }

static void settings_missing_file_defaults(void) {
    CHECK(defaults(boost_settings_read("/nonexistent/dir/settings.json")));
    CHECK(defaults(boost_settings_read(NULL)));
    printf("  ok   settings_missing_file_defaults\n");
}
static void settings_reads_each_key(void) {
    boost_settings_t s = read_text(@"{\"enabled\":false}");
    CHECK(!s.enabled && s.concurrent_compute && s.notch && s.small_passes && s.merge_passes);
    s = read_text(@"{\"concurrent_compute\":false}");
    CHECK(!s.concurrent_compute && s.enabled && s.notch && s.small_passes && s.merge_passes);
    s = read_text(@"{\"notch\":false}");
    CHECK(!s.notch && s.enabled && s.concurrent_compute && s.small_passes && s.merge_passes);
    s = read_text(@"{\"small_passes\":false}");
    CHECK(!s.small_passes && s.enabled && s.concurrent_compute && s.notch && s.merge_passes);
    s = read_text(@"{\"merge_passes\":false,\"extra\":1}");
    CHECK(!s.merge_passes && s.enabled && s.concurrent_compute && s.notch && s.small_passes && s.trim_memory);
    s = read_text(@"{\"trim_memory\":false}");
    CHECK(!s.trim_memory && s.enabled && s.concurrent_compute && s.notch && s.small_passes && s.merge_passes);
    s = read_text(@"{\"layer_scaling\":true}");
    CHECK(s.layer_scaling);
    s.layer_scaling = false;
    CHECK(defaults(s));
    CHECK(defaults(read_text(@"{\"layer_scaling\":1}")));
    s = read_text(@"{\"notch\":true,\"enabled\":true}");
    CHECK(defaults(s));
    printf("  ok   settings_reads_each_key\n");
}
static void settings_bad_json_defaults(void) {
    CHECK(defaults(read_text(@"{")));
    CHECK(defaults(read_text(@"[]")));
    CHECK(defaults(read_text(@"")));
    CHECK(defaults(read_text(@"{\"notch\":\"no\",\"enabled\":0}")));
    CHECK(defaults(read_text(@"{\"notch\":null,\"small_passes\":[false],\"merge_passes\":{}}")));
    printf("  ok   settings_bad_json_defaults\n");
}
static void settings_folder_from_home(void) {
    setenv("HOME", "/tmp/h", 1);
    CHECK(!strcmp(boost_folder(), "/tmp/h/Library/Application Support/poe2-mac-boost"));
    CHECK(!strcmp(boost_settings_path(), "/tmp/h/Library/Application Support/poe2-mac-boost/settings.json"));
    unsetenv("HOME");
    CHECK(boost_folder() == NULL);
    CHECK(boost_settings_path() == NULL);
    printf("  ok   settings_folder_from_home\n");
}

int main(void) {
    @autoreleasepool {
        settings_missing_file_defaults();
        settings_reads_each_key();
        settings_bad_json_defaults();
        settings_folder_from_home();
    }
    return failures ? 1 : 0;
}
