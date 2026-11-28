# Agent integration: an editor context per project window (selection, project
# folder, buffers, diff review) and the agent transports attached to it.
add_library(AgentBridge STATIC)
file(GLOB _src CONFIGURE_DEPENDS src/*.cc src/*.mm)
target_sources(AgentBridge PRIVATE ${_src})
textmate_framework(AgentBridge)
target_link_libraries(AgentBridge PUBLIC
  DocumentWindow OakTextView Preferences document ns settings text xdiff
  "-framework Cocoa" "-framework Network" "-framework WebKit")

textmate_add_tests(AgentBridge)
