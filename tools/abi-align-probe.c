// The same baseline the ABI oracle uses. Several Win32 structs have
// version-gated definitions, so a probe that does not pin the baseline
// compares a different struct than the oracle does.
#ifndef WIN32_WINNT
#define WIN32_WINNT 0x0A00
#endif
#ifndef NTDDI_VERSION
#define NTDDI_VERSION 0x0A000000
#endif

#include <windows.h>
#include <stdio.h>

#define P(t) printf("%s %zu %zu\n", #t, sizeof(t), _Alignof(t));

int main(void) {
    P(ACTIVATION_CONTEXT_COMPATIBILITY_INFORMATION)
    P(ATTACH_VIRTUAL_DISK_PARAMETERS)
    P(COMPATIBILITY_CONTEXT_ELEMENT)
    P(EMREXTCREATEPEN)
    // IPV6_ADDRESS_EX needs ws2ipdef.h
    P(MEMORY_BASIC_INFORMATION64)
    P(POWER_SESSION_RIT_STATE)
    P(SCRUB_DATA_INPUT)
    P(SLIST_ENTRY)
    P(SLIST_HEADER)
    P(TIMECAPS)
    P(M128A)
    P(ARM64_NT_NEON128)
    P(XSAVE_AREA_HEADER)
    P(XSAVE_FORMAT)
    // WHEA128A is in winnt.h under a different guard
    P(MEMORY_PARTITION_DEDICATED_MEMORY_INFORMATION)
    P(MEM_EXTENDED_PARAMETER)
    // DNS_QUERY_CANCEL needs dnssapi.h
    return 0;
}
