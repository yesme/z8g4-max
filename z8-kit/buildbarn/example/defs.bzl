def _impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name)
    ctx.actions.run(["g++", "-O2", "-o", out.as_output(), ctx.attrs.src], category = "cxx")
    return [DefaultInfo(default_output = out)]

hello = rule(impl = _impl, attrs = {"src": attrs.source()})
