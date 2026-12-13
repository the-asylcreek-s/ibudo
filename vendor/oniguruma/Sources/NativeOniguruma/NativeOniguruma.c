// Native counterpart of vscode-oniguruma's onig.cc, the scanner behind Shiki's onig.wasm.
// Search semantics, per-regex result caching, and UTF-16 offset mapping match it exactly so tokens are unchanged.
#include "NativeOniguruma.h"
#include "onig/oniguruma.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

// onig.cc reports no match when a pattern has more capture groups than this.
enum { MaxRegions = 1000 };

typedef struct {
  regex_t *regex;  // owned by the scanner's regset
  OnigRegion *region;
  bool hasGAnchor;
  uint64_t lastStringID;
  int lastPosition;
  OnigOptionType lastOption;
  bool lastMatched;
} Regex;

typedef struct {
  OnigRegSet *set;
  Regex *regexes;
  int count;
} Scanner;

typedef struct {
  uint64_t id;
  unsigned char *utf8;  // points just past this struct for pure-ASCII text, else a separate allocation
  int utf8Length;
  int utf16Length;
  int *utf16ToUTF8;  // NULL when every code unit is ASCII
  int *utf8ToUTF16;
} Text;

static JSClassRef scannerClass;
static JSClassRef textClass;
static atomic_uint_fast64_t nextTextID = 1;

// Public JavaScriptCore symbol that is only declared in its private headers.
extern void JSReportExtraMemoryCost(JSContextRef context, size_t size);

static bool usesInlineUTF8(const Text *text) { return text->utf8 == (const unsigned char *)(text + 1); }

static void freeText(Text *text) {
  if (!text) return;
  if (!usesInlineUTF8(text)) free(text->utf8);
  free(text->utf16ToUTF8);
  free(text->utf8ToUTF16);
  free(text);
}

static void freeScanner(Scanner *scanner) {
  if (!scanner) return;
  for (int i = 0; i < scanner->count; i++) onig_region_free(scanner->regexes[i].region, 1);
  if (scanner->set) onig_regset_free(scanner->set);
  free(scanner->regexes);
  free(scanner);
}

static void finalizeScanner(JSObjectRef object) { freeScanner(JSObjectGetPrivate(object)); }
static void finalizeText(JSObjectRef object) { freeText(JSObjectGetPrivate(object)); }

static JSValueRef fail(JSContextRef context, JSValueRef *exception, const char *message) {
  JSStringRef string = JSStringCreateWithUTF8CString(message);
  JSValueRef argument = JSValueMakeString(context, string);
  JSStringRelease(string);
  *exception = JSObjectMakeError(context, 1, &argument, NULL);
  return JSValueMakeUndefined(context);
}

/// Encodes like Shiki's UtfString, including its offset maps for surrogate pairs and lone surrogates.
static Text *makeText(JSStringRef string) {
  size_t utf16Length = JSStringGetLength(string);
  const JSChar *units = JSStringGetCharactersPtr(string);
  // Pure ASCII (nearly all source) needs no offset maps: UTF-16 index == UTF-8 byte offset.
  // Text and bytes share one allocation.
  Text *ascii = calloc(1, sizeof(Text) + utf16Length + 1);
  if (ascii) {
    unsigned char *bytes = (unsigned char *)(ascii + 1);
    size_t i = 0;
    for (; i < utf16Length && units[i] < 0x80; i++) bytes[i] = (unsigned char)units[i];
    if (i == utf16Length) {
      ascii->id = atomic_fetch_add(&nextTextID, 1);
      ascii->utf8 = bytes;
      ascii->utf8Length = (int)utf16Length;
      ascii->utf16Length = (int)utf16Length;
      return ascii;
    }
    free(ascii);
  }
  Text *text = calloc(1, sizeof(Text));
  unsigned char *utf8 = malloc(utf16Length * 3 + 1);
  int *utf16ToUTF8 = malloc(sizeof(int) * (utf16Length + 1));
  int *utf8ToUTF16 = malloc(sizeof(int) * (utf16Length * 3 + 1));
  if (!text || !utf8 || !utf16ToUTF8 || !utf8ToUTF16) {
    free(text);
    free(utf8);
    free(utf16ToUTF8);
    free(utf8ToUTF16);
    return NULL;
  }
  int length = 0;
  for (size_t i = 0; i < utf16Length; i++) {
    uint32_t codePoint = units[i];
    bool pair = codePoint >= 0xD800 && codePoint <= 0xDBFF && i + 1 < utf16Length && units[i + 1] >= 0xDC00 &&
      units[i + 1] <= 0xDFFF;
    if (pair) codePoint = 0x10000 + ((codePoint - 0xD800) << 10) + (units[i + 1] - 0xDC00);
    utf16ToUTF8[i] = length;
    if (pair) utf16ToUTF8[i + 1] = length;
    int bytes = codePoint < 0x80 ? 1 : codePoint < 0x800 ? 2 : codePoint < 0x10000 ? 3 : 4;
    for (int k = 0; k < bytes; k++) utf8ToUTF16[length + k] = (int)i;
    switch (bytes) {
    case 1:
      utf8[length++] = codePoint;
      break;
    case 2:
      utf8[length++] = 0xC0 | (codePoint >> 6);
      utf8[length++] = 0x80 | (codePoint & 0x3F);
      break;
    case 3:
      utf8[length++] = 0xE0 | (codePoint >> 12);
      utf8[length++] = 0x80 | ((codePoint >> 6) & 0x3F);
      utf8[length++] = 0x80 | (codePoint & 0x3F);
      break;
    default:
      utf8[length++] = 0xF0 | (codePoint >> 18);
      utf8[length++] = 0x80 | ((codePoint >> 12) & 0x3F);
      utf8[length++] = 0x80 | ((codePoint >> 6) & 0x3F);
      utf8[length++] = 0x80 | (codePoint & 0x3F);
    }
    if (pair) i++;
  }
  utf16ToUTF8[utf16Length] = length;
  utf8ToUTF16[length] = (int)utf16Length;
  text->id = atomic_fetch_add(&nextTextID, 1);
  text->utf8 = utf8;
  text->utf8Length = length;
  text->utf16Length = (int)utf16Length;
  text->utf16ToUTF8 = utf16ToUTF8;
  text->utf8ToUTF16 = utf8ToUTF16;
  return text;
}

static int utf8Offset(const Text *text, int utf16Offset) {
  if (!text->utf16ToUTF8) return utf16Offset;
  if (utf16Offset < 0) return 0;
  if (utf16Offset > text->utf16Length) return text->utf8Length;
  return text->utf16ToUTF8[utf16Offset];
}

/// Unmatched groups report -1; the shim converts it exactly as Shiki reads it back from the WASM heap.
static int utf16Offset(const Text *text, int utf8Offset) {
  if (!text->utf8ToUTF16) return utf8Offset;
  if (utf8Offset < 0 || utf8Offset > text->utf8Length) return text->utf16Length;
  return text->utf8ToUTF16[utf8Offset];
}

static bool hasGAnchor(const unsigned char *pattern, int length) {
  for (int i = 0; i + 1 < length; i++) {
    if (pattern[i] == '\\' && pattern[i + 1] == 'G') return true;
  }
  return false;
}

static JSValueRef createScanner(JSContextRef context, JSObjectRef function, JSObjectRef this, size_t count,
                                const JSValueRef arguments[], JSValueRef *exception) {
  if (count < 1 || !JSValueIsArray(context, arguments[0])) return fail(context, exception, "Expected patterns");
  JSObjectRef patterns = JSValueToObject(context, arguments[0], exception);
  JSStringRef lengthName = JSStringCreateWithUTF8CString("length");
  int patternCount = (int)JSValueToNumber(context, JSObjectGetProperty(context, patterns, lengthName, NULL), NULL);
  JSStringRelease(lengthName);
  Scanner *scanner = calloc(1, sizeof(Scanner));
  regex_t **regexes = calloc(patternCount ? patternCount : 1, sizeof(regex_t *));
  if (scanner) scanner->regexes = calloc(patternCount ? patternCount : 1, sizeof(Regex));
  if (!scanner || !regexes || !scanner->regexes) {
    free(regexes);
    freeScanner(scanner);
    return fail(context, exception, "Out of memory");
  }
  size_t patternBytes = 0;
  for (int i = 0; i < patternCount; i++) {
    JSStringRef source = JSValueToStringCopy(context, JSObjectGetPropertyAtIndex(context, patterns, i, NULL), exception);
    Text *pattern = source ? makeText(source) : NULL;
    if (source) JSStringRelease(source);
    OnigErrorInfo info;
    int status = pattern ? onig_new(&regexes[i], pattern->utf8, pattern->utf8 + pattern->utf8Length,
                                    ONIG_OPTION_CAPTURE_GROUP, ONIG_ENCODING_UTF8, ONIG_SYNTAX_DEFAULT, &info)
                         : ONIGERR_MEMORY;
    if (status == ONIG_NORMAL) {
      patternBytes += pattern->utf8Length;
      scanner->regexes[i] = (Regex){.regex = regexes[i], .region = onig_region_new(),
                                    .hasGAnchor = hasGAnchor(pattern->utf8, pattern->utf8Length)};
    }
    freeText(pattern);
    if (status != ONIG_NORMAL) {
      for (int j = 0; j < i; j++) onig_free(regexes[j]);
      free(regexes);
      scanner->count = i;
      freeScanner(scanner);
      UChar message[ONIG_MAX_ERROR_MESSAGE_LEN];
      onig_error_code_to_str(message, status, &info);
      return fail(context, exception, (const char *)message);
    }
    scanner->count = i + 1;
  }
  int status = onig_regset_new(&scanner->set, patternCount, regexes);
  if (status != ONIG_NORMAL) {
    for (int i = 0; i < patternCount; i++) onig_free(regexes[i]);
    free(regexes);
    freeScanner(scanner);
    return fail(context, exception, "Could not create scanner");
  }
  free(regexes);
  // Compiled regexes are native memory the collector cannot see; report a rough estimate so it paces collections.
  JSReportExtraMemoryCost(context, patternCount * sizeof(Regex) + patternBytes * 32);
  return JSObjectMake(context, scannerClass, scanner);
}

/// Frees the compiled regexes now. The pointer is cleared so the finalizer and repeat calls are no-ops.
static JSValueRef disposeScanner(JSContextRef context, JSObjectRef function, JSObjectRef this, size_t count,
                                 const JSValueRef arguments[], JSValueRef *exception) {
  if (count > 0 && JSValueIsObjectOfClass(context, arguments[0], scannerClass)) {
    JSObjectRef object = (JSObjectRef)arguments[0];
    freeScanner(JSObjectGetPrivate(object));
    JSObjectSetPrivate(object, NULL);
  }
  return JSValueMakeUndefined(context);
}

static JSValueRef createString(JSContextRef context, JSObjectRef function, JSObjectRef this, size_t count,
                               const JSValueRef arguments[], JSValueRef *exception) {
  if (count < 1) return fail(context, exception, "Expected string");
  JSStringRef string = JSValueToStringCopy(context, arguments[0], exception);
  if (!string) return JSValueMakeUndefined(context);
  Text *text = makeText(string);
  JSStringRelease(string);
  if (!text) return fail(context, exception, "Out of memory");
  return JSObjectMake(context, textClass, text);
}

static JSValueRef disposeString(JSContextRef context, JSObjectRef function, JSObjectRef this, size_t count,
                                const JSValueRef arguments[], JSValueRef *exception) {
  if (count > 0 && JSValueIsObjectOfClass(context, arguments[0], textClass)) {
    JSObjectRef object = (JSObjectRef)arguments[0];
    freeText(JSObjectGetPrivate(object));
    JSObjectSetPrivate(object, NULL);
  }
  return JSValueMakeUndefined(context);
}

static OnigRegion *search(Regex *regex, const Text *text, int position, OnigOptionType options) {
  // \G targets the current search position, so a cached later match does not apply.
  if (!regex->hasGAnchor && regex->lastStringID == text->id && regex->lastOption == options &&
      regex->lastPosition <= position) {
    if (!regex->lastMatched) return NULL;
    if (regex->region->beg[0] >= position) return regex->region;
  }
  regex->lastStringID = text->id;
  regex->lastPosition = position;
  regex->lastOption = options;
  int status = onig_search(regex->regex, text->utf8, text->utf8 + text->utf8Length, text->utf8 + position,
                           text->utf8 + text->utf8Length, regex->region, options);
  regex->lastMatched = status >= 0;
  return regex->lastMatched ? regex->region : NULL;
}

/// Writes [pattern index, start0, end0, start1, end1, ...] into the results array and returns the capture count, or -1.
static JSValueRef findNextMatch(JSContextRef context, JSObjectRef function, JSObjectRef this, size_t count,
                                const JSValueRef arguments[], JSValueRef *exception) {
  if (count < 5 || !JSValueIsObjectOfClass(context, arguments[0], scannerClass) ||
      !JSValueIsObjectOfClass(context, arguments[1], textClass))
    return fail(context, exception, "Expected scanner and string");
  Scanner *scanner = JSObjectGetPrivate((JSObjectRef)arguments[0]);
  Text *text = JSObjectGetPrivate((JSObjectRef)arguments[1]);
  if (!scanner) return fail(context, exception, "Scanner was disposed");
  if (!text) return fail(context, exception, "String was disposed");
  JSObjectRef resultsObject = JSValueToObject(context, arguments[4], exception);
  if (!resultsObject || JSValueGetTypedArrayType(context, resultsObject, NULL) != kJSTypedArrayTypeInt32Array)
    return fail(context, exception, "Expected Int32Array results");
  size_t capacity = JSObjectGetTypedArrayLength(context, resultsObject, NULL);
  int32_t *results = JSObjectGetTypedArrayBytesPtr(context, resultsObject, NULL);
  int position = utf8Offset(text, (int)JSValueToNumber(context, arguments[2], NULL));
  OnigOptionType options = (OnigOptionType)JSValueToNumber(context, arguments[3], NULL);

  OnigRegion *best = NULL;
  int bestIndex = 0;
  if (text->utf8Length < 1000) {
    // For short strings the RegSet API is faster; longer strings benefit from per-regex caching.
    int location;
    bestIndex = onig_regset_search(scanner->set, text->utf8, text->utf8 + text->utf8Length, text->utf8 + position,
                                   text->utf8 + text->utf8Length, ONIG_REGSET_POSITION_LEAD, options, &location);
    if (bestIndex >= 0) best = onig_regset_get_region(scanner->set, bestIndex);
  } else {
    int bestLocation = 0;
    for (int i = 0; i < scanner->count; i++) {
      OnigRegion *region = search(&scanner->regexes[i], text, position, options);
      if (!region || region->num_regs <= 0) continue;
      int location = region->beg[0];
      if (!best || location < bestLocation) {
        bestLocation = location;
        best = region;
        bestIndex = i;
      }
      if (location == position) break;
    }
  }
  if (!best || best->num_regs > MaxRegions || capacity < 1 + 2 * (size_t)best->num_regs)
    return JSValueMakeNumber(context, -1);
  results[0] = bestIndex;
  for (int i = 0; i < best->num_regs; i++) {
    results[1 + 2 * i] = utf16Offset(text, best->beg[i]);
    results[2 + 2 * i] = utf16Offset(text, best->end[i]);
  }
  return JSValueMakeNumber(context, best->num_regs);
}

static void initialize(void) {
  OnigEncoding encodings[] = {ONIG_ENCODING_UTF8};
  onig_initialize(encodings, 1);
  JSClassDefinition scanner = kJSClassDefinitionEmpty;
  scanner.className = "OnigScanner";
  scanner.finalize = finalizeScanner;
  scannerClass = JSClassCreate(&scanner);
  JSClassDefinition text = kJSClassDefinitionEmpty;
  text.className = "OnigString";
  text.finalize = finalizeText;
  textClass = JSClassCreate(&text);
}

static void define(JSContextRef context, JSObjectRef object, const char *name, JSObjectCallAsFunctionCallback callback) {
  JSStringRef string = JSStringCreateWithUTF8CString(name);
  JSObjectSetProperty(context, object, string, JSObjectMakeFunctionWithCallback(context, string, callback),
                      kJSPropertyAttributeReadOnly, NULL);
  JSStringRelease(string);
}

void ibudo_oniguruma_install(JSGlobalContextRef context) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, initialize);
  JSObjectRef binding = JSObjectMake(context, NULL, NULL);
  define(context, binding, "createScanner", createScanner);
  define(context, binding, "disposeScanner", disposeScanner);
  define(context, binding, "createString", createString);
  define(context, binding, "disposeString", disposeString);
  define(context, binding, "findNextMatch", findNextMatch);
  JSStringRef name = JSStringCreateWithUTF8CString("__ibudoOniguruma");
  JSObjectSetProperty(context, JSContextGetGlobalObject(context), name, binding, kJSPropertyAttributeReadOnly, NULL);
  JSStringRelease(name);
}
