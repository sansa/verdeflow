"""Live INA260 transport over Linux i2c-dev using smbus2 (MIT), for an INA260 on
a Raspberry Pi (/dev/i2c-1 on the GPIO header). Install with the collector's
[ina260] extra. Run as an unprivileged user in the `i2c` group, never as root.

It opens only the commissioned bus and talks only to the commissioned address
(meter adapter contract §9). INA260 registers are 16-bit big-endian; SMBus word
transfers are little-endian, so every word is byte-swapped. Kernel errors map
onto the contract's failure signals: a timeout or busy bus is TransportTimeout
(possibly transient); any other I/O error (remote I/O error on a missing ACK,
no such device) is TransportDisconnected. The clock, sleep, and bus factory are
injectable so the transport is tested without hardware.
"""
import datetime
import errno
import time
from typing import Callable, Optional

from .contract import ConfigInvalid, DeviceMismatch, TransportDisconnected, TransportTimeout
from .ina260 import (
    REG_BUS_VOLTAGE, REG_CONFIG, REG_CURRENT, REG_DIE_ID, REG_MANUFACTURER_ID, REG_MASK_ENABLE, REG_POWER,
    conversion_period_from_register,
)

TIMEOUT_ERRNOS = {errno.ETIMEDOUT, errno.EAGAIN, errno.EBUSY}


def swap16(word: int) -> int:
    return ((word & 0xFF) << 8) | ((word >> 8) & 0xFF)


def _utc_now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def _smbus_factory():
    try:
        import smbus2
    except ImportError as error:  # pragma: no cover - exercised only without the extra
        raise ConfigInvalid("smbus2 is not installed: pip install 'verdeflow-collector[ina260]'") from error
    return smbus2.SMBus, f"smbus2 {getattr(smbus2, '__version__', 'unknown')}"


class SMBusTransport:
    def __init__(self, i2c_bus: int, address: int, *, bus_factory: Optional[Callable] = None,
                 clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep,
                 utc_now: Callable[[], str] = _utc_now):
        self.i2c_bus = int(i2c_bus)
        self.address = int(address)
        self._bus_factory = bus_factory
        self.driver = "smbus2" if bus_factory is None else "injected-bus"
        self._clock = clock
        self._sleep = sleep
        self._utc_now = utc_now
        self._bus = None
        self._t0: Optional[float] = None
        self._settle_s = 0.0

    # -- bus access ---------------------------------------------------------
    def _open(self):
        if self._bus is not None:
            return self._bus
        factory = self._bus_factory
        if factory is None:
            factory, self.driver = _smbus_factory()
        try:
            self._bus = factory(self.i2c_bus)
        except FileNotFoundError as error:
            raise TransportDisconnected(f"/dev/i2c-{self.i2c_bus} does not exist (is I2C enabled?)") from error
        except PermissionError as error:
            raise ConfigInvalid(f"no permission for /dev/i2c-{self.i2c_bus}: run the collector as a member of "
                                f"the i2c group") from error
        except OSError as error:
            raise self._map(error, "open") from error
        return self._bus

    def _map(self, error: OSError, operation: str):
        where = f"{operation} on i2c-{self.i2c_bus} @0x{self.address:02x}"
        if isinstance(error, TimeoutError) or error.errno in TIMEOUT_ERRNOS:
            return TransportTimeout(f"{where} timed out ({error.strerror or error})")
        return TransportDisconnected(f"{where} failed: {error.strerror or error} (errno {error.errno})")

    def _read(self, register: int) -> int:
        try:
            return swap16(self._open().read_word_data(self.address, register))
        except OSError as error:
            raise self._map(error, f"read 0x{register:02x}") from error

    def _write(self, register: int, value: int) -> None:
        try:
            self._open().write_word_data(self.address, register, swap16(value & 0xFFFF))
        except OSError as error:
            raise self._map(error, f"write 0x{register:02x}") from error

    # -- Transport ----------------------------------------------------------
    def read_identity(self) -> dict:
        return {"manufacturer_id": self._read(REG_MANUFACTURER_ID), "die_id": self._read(REG_DIE_ID),
                "config": self._read(REG_CONFIG)}

    def configure(self, config_word: int) -> None:
        self._write(REG_CONFIG, config_word)
        readback = self._read(REG_CONFIG)
        if readback != config_word:
            raise DeviceMismatch(f"configuration 0x{config_word:04x} did not take effect (read back 0x{readback:04x})")
        self._settle_s = conversion_period_from_register(config_word)

    def begin(self) -> str:
        # Let the first conversion with the new settings complete before t0.
        self._sleep(self._settle_s)
        self._t0 = self._clock()
        return self._utc_now()

    def read_sample(self, due_s: float) -> dict:
        if self._t0 is None:
            raise TransportDisconnected("read_sample before begin")
        wait = self._t0 + due_s - self._clock()
        if wait > 0:
            self._sleep(wait)
        before = self._clock()
        current = self._read(REG_CURRENT)
        bus_voltage = self._read(REG_BUS_VOLTAGE)
        power = self._read(REG_POWER)
        mask_enable = self._read(REG_MASK_ENABLE)
        after = self._clock()
        return {"t": before - self._t0, "current": current, "bus_voltage": bus_voltage, "power": power,
                "mask_enable": mask_enable, "latency_s": after - before}

    def close(self) -> None:
        if self._bus is not None:
            try:
                self._bus.close()
            finally:
                self._bus = None
