package com.expenselog

internal class IntegrityProviderState<T : Any> {
    private var generation = 0L
    private var active: Long? = null
    private var activeProject: Long? = null
    private var cachedProject: Long? = null
    private var cached: T? = null
    private var disposed = false
    private var abandoned = false

    fun begin(project: Long): Long? {
        if (disposed || active != null) return null
        val id = ++generation
        active = id
        activeProject = project
        abandoned = false
        if (cachedProject != project) {
            cachedProject = null
            cached = null
        }
        return id
    }

    fun isActive(id: Long): Boolean = !disposed && active == id && !abandoned

    fun abandon(id: Long): Boolean {
        if (!isActive(id)) return false
        abandoned = true
        return true
    }

    fun provider(id: Long): T? = if (isActive(id) && activeProject == cachedProject) cached else null

    fun prepared(id: Long, provider: T): Boolean {
        if (!isActive(id)) return false
        cachedProject = activeProject
        cached = provider
        return true
    }

    fun invalidate(id: Long, provider: T) {
        if (isActive(id) && cached === provider) {
            cached = null
            cachedProject = null
        }
    }

    fun finish(id: Long): Boolean {
        if (disposed || active != id) return false
        active = null
        activeProject = null
        abandoned = false
        return true
    }

    fun dispose() {
        disposed = true
        active = null
        activeProject = null
        cached = null
        cachedProject = null
    }
}
