#ifndef CCOREKITERRORTRACE_H
#define CCOREKITERRORTRACE_H

/// Receives the box of an error that is about to be thrown: the pointer an `any Error` holds.
typedef void (*corekit_will_throw_fn)(void *error);

/// Makes the Swift runtime call `handler` on every `throw` of an `any Error`, on the throwing thread, before the stack
/// unwinds. A handler set earlier, such as a test framework's, still runs after it. An error thrown inside `handler`
/// does not call it again. Call it once.
void corekit_install_will_throw(corekit_will_throw_fn handler);

#endif
