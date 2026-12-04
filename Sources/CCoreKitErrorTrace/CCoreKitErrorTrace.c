#include "CCoreKitErrorTrace.h"
#include <stdatomic.h>
#include <stdbool.h>

// The hook `swift_willThrow` calls when it is set. The runtime declares it as a `std::atomic` of the function pointer.
extern _Atomic(corekit_will_throw_fn) _swift_willThrow;

static corekit_will_throw_fn handler;
static _Atomic(corekit_will_throw_fn) previous;
static _Thread_local bool in_handler;

// Swift finds the handler's own frames in a backtrace by this function's name.
static void corekit_will_throw(void *error) {
    if (!in_handler) {
        in_handler = true;
        handler(error);
        in_handler = false;
    }
    corekit_will_throw_fn next = previous;
    if (next) next(error);
}

void corekit_install_will_throw(corekit_will_throw_fn new_handler) {
    handler = new_handler;
    previous = atomic_exchange(&_swift_willThrow, corekit_will_throw);
}
