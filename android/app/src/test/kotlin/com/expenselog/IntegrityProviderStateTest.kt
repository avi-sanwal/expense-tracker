package com.expenselog

import org.junit.Assert.*
import org.junit.Test

class IntegrityProviderStateTest {
    @Test fun reusesSameProjectAndRejectsConcurrentRequests() {
        val state = IntegrityProviderState<Any>()
        val first = state.begin(12)!!
        val provider = Any()
        assertNull(state.begin(12))
        assertTrue(state.prepared(first, provider))
        assertTrue(state.finish(first))
        val next = state.begin(12)!!
        assertSame(provider, state.provider(next))
        assertTrue(state.finish(next))
        val other = state.begin(13)!!
        assertNull(state.provider(other))
    }

    @Test fun staleCallbacksCannotCacheOrEvictAfterTimeoutOrDispose() {
        val state = IntegrityProviderState<Any>()
        val timedOut = state.begin(12)!!
        assertTrue(state.abandon(timedOut))
        assertNull(state.begin(12))
        assertFalse(state.prepared(timedOut, Any()))
        assertTrue(state.finish(timedOut))
        val current = state.begin(12)!!
        val provider = Any()
        assertTrue(state.prepared(current, provider))
        assertFalse(state.prepared(timedOut, Any()))
        state.invalidate(timedOut, provider)
        assertSame(provider, state.provider(current))
        state.dispose()
        assertFalse(state.finish(current))
        assertNull(state.begin(12))
        assertFalse(state.prepared(current, provider))
    }

    @Test fun invalidProviderIsEvictedForLaterExplicitRetry() {
        val state = IntegrityProviderState<Any>()
        val first = state.begin(12)!!
        val provider = Any()
        assertTrue(state.prepared(first, provider))
        state.invalidate(first, provider)
        assertTrue(state.finish(first))
        val retry = state.begin(12)!!
        assertNull(state.provider(retry))
    }
}
