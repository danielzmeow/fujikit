// Only the in-memory device is allowed to opt into synthetic RAFs. Never infer
// simulation from a USB product string or from the mere presence of an adapter.
export const virtualDevices = new WeakSet<object>()
