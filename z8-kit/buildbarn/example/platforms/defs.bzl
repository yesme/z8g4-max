load(":executor.bzl", "linux_worker_executor")

def _impl(ctx):
    platform = ExecutionPlatformInfo(
        label = ctx.label.raw_target(),
        configuration = ConfigurationInfo(constraints = {}, values = {}),
        executor_config = linux_worker_executor(),
    )
    return [DefaultInfo(), ExecutionPlatformRegistrationInfo(platforms = [platform])]

z8_platforms = rule(impl = _impl, attrs = {})
