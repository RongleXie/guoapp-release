// Adapted from XHXYT/guoapp_ohos 6e01196 scripts/build_native.py (GPL-3.0).
// Derived from Go runtime/cgo/gcc_android.c. See GO-LICENSE.
// OpenHarmony (musl) adaptation of runtime/cgo/gcc_android.c:
// no bionic TLS_SLOT_APP or android_get_device_api_level, and no
// dlopen("libc.so") (not guaranteed resolvable in OHOS app linker
// namespaces). Always use the portable pthread_key scan; on musl
// TPIDR_EL0 points at struct pthread whose tsd[] lies in low memory.
#include <pthread.h>
#include "libcgo.h"

#define magic1 (0x23581321345589ULL)

static void
inittls(void **tlsg, void **tlsbase)
{
	pthread_key_t k;
	int i, err;

	err = pthread_key_create(&k, NULL);
	if(err != 0) {
		fatalf("pthread_key_create failed: %d", err);
	}
	pthread_setspecific(k, (void*)magic1);
	for (i=0; i<384; i++) {
		if (*(tlsbase+i) == (void*)magic1) {
			*tlsg = (void*)(i*sizeof(void *));
			pthread_setspecific(k, 0);
			return;
		}
	}
	fatalf("inittls: could not find pthread key");
}

void (*x_cgo_inittls)(void **tlsg, void **tlsbase) = inittls;
