local hs = {status = "Progressing", message = "Waiting for current route parents"}
if obj.status == nil or obj.status.parents == nil then
  return hs
end
for _, ref in ipairs(obj.spec.parentRefs or {}) do
  local ready = false
  for _, parent in ipairs(obj.status.parents) do
    local actual = parent.parentRef
    if actual.name == ref.name and
       (actual.namespace or obj.metadata.namespace) == (ref.namespace or obj.metadata.namespace) and
       actual.sectionName == ref.sectionName and actual.port == ref.port and
       (actual.group or "gateway.networking.k8s.io") == (ref.group or "gateway.networking.k8s.io") and
       (actual.kind or "Gateway") == (ref.kind or "Gateway") then
      local accepted, resolved, programmed = false, false, false
      for _, condition in ipairs(parent.conditions or {}) do
        if condition.observedGeneration == obj.metadata.generation then
          if condition.status == "False" then
            return {status = "Degraded", message = condition.message or condition.reason}
          end
          if condition.type == "Accepted" and condition.status == "True" then accepted = true end
          if condition.type == "ResolvedRefs" and condition.status == "True" then resolved = true end
          if condition.type == "Programmed" and condition.status == "True" then programmed = true end
        end
      end
      ready = accepted and resolved and programmed
    end
  end
  if not ready then return hs end
end
return {status = "Healthy", message = "Current route parents accepted and programmed"}

