hs = { status = "Progressing", message = "Creating the app's cloud resources" }
if obj.status ~= nil then
  if obj.status.state == "ERROR" then
    hs.status = "Degraded"
    hs.message = "kro failed to create the app's cloud resources"
  end
  if obj.status.conditions ~= nil then
    for _, c in ipairs(obj.status.conditions) do
      local current = c.observedGeneration == nil or c.observedGeneration == obj.metadata.generation
      if c.type == "Ready" and c.status == "True" and current then
        hs.status = "Healthy"
        hs.message = "Cloud resources ready"
      elseif c.type == "Ready" and c.message ~= nil and c.message ~= "" then
        hs.message = c.message
      end
    end
  end
end
return hs

