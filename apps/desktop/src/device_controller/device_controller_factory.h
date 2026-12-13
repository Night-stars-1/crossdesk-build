/*
 * @Author: DI JUNKUN
 * @Date: 2023-12-14
 * Copyright (c) 2023 by DI JUNKUN, All Rights Reserved.
 */

#ifndef _DEVICE_CONTROLLER_FACTORY_H_
#define _DEVICE_CONTROLLER_FACTORY_H_

#include "device_controller.h"

namespace crossdesk {

#ifdef __APPLE__
class MacLoginWindowInput;
#endif

class DeviceControllerFactory {
 public:
  enum Device { Mouse = 0, Keyboard };

 public:
  virtual ~DeviceControllerFactory() {}

 public:
  DeviceController* Create(Device device);
#ifdef __APPLE__
  explicit DeviceControllerFactory(MacLoginWindowInput* login_input = nullptr)
      : login_input_(login_input) {}

 private:
  MacLoginWindowInput* const login_input_;
#endif
};
}  // namespace crossdesk
#endif
