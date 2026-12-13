#include "device_controller_factory.h"

#include "keyboard_capturer.h"
#include "mouse_controller.h"

namespace crossdesk {

DeviceController* DeviceControllerFactory::Create(Device device) {
  switch (device) {
    case Mouse:
      return new PlatformMouseController(login_input_);
    case Keyboard:
      return new PlatformKeyboardCapturer(login_input_);
    default:
      return nullptr;
  }
}

}  // namespace crossdesk
