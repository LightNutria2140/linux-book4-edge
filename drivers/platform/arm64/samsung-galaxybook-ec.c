// SPDX-License-Identifier: GPL-2.0-only OR BSD-2-Clause
/*
 * Copyright (c) 2026 Antheas Kapenekakis <lkml@antheas.dev>
 *
 * Report battery and AC adapter status and control the keyboard backlight
 * through the ENE KB9058 EC mailbox, and report EC hotkey events.
 * Pass the USB-C PD contract to the EC as the charger input limit.
 * The NP750XQB ACPI ECTC, BATC and ADP1 methods describe the battery
 * register layout used here.
 * Fn+F1 (Samsung Settings key) is reported as KEY_PROG1 and Fn+F10 ("block
 * recording") as the microphone mute key.
 * The fan/performance mode is in the performance_mode sysfs file: the
 * platform_profile class refuses to load without ACPI, so it is not used.
 * The battery charge limit ("Protect battery" in Samsung Settings) is
 * charge_control_end_threshold. The EC keeps it across restarts but not
 * across a BIOS reset; Windows sends it again at every start, here that is
 * left to userspace.
 * The EC runs the fan itself and reports its level (0-4) in type 4 event
 * packets; hwmon fan1_input turns that into the firmware's FAN0 RPM table.
 */

#include <linux/bitops.h>
#include <linux/cleanup.h>
#include <linux/delay.h>
#include <linux/devm-helpers.h>
#include <linux/errno.h>
#include <linux/hwmon.h>
#include <linux/i2c.h>
#include <linux/input.h>
#include <linux/interrupt.h>
#include <linux/leds.h>
#include <linux/minmax.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/notifier.h>
#include <linux/of.h>
#include <linux/pm.h>
#include <linux/power_supply.h>
#include <linux/platform_profile.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/workqueue.h>

#define GALAXYBOOK_EC_FLAGS		0x80
#define GALAXYBOOK_EC_BAT_STATUS	0x84
#define GALAXYBOOK_EC_REMAINING		0xa0
#define GALAXYBOOK_EC_BAT_VOLTAGE	0xa4
#define GALAXYBOOK_EC_CAPACITY		0xb0
#define GALAXYBOOK_EC_DESIGN_VOLTAGE	0xb4
#define GALAXYBOOK_EC_CYCLES		0xd0

/* EC event packet: [type, length, code/value, ...] */
#define GALAXYBOOK_EC_EVENT_TYPE_HOTKEY		0x01
#define GALAXYBOOK_EC_EVENT_TYPE_FAN		0x04	/* byte 2: fan level 0-4 */

/* FAN0.FANT in the Galaxy Book4 Edge DSDT: RPM for fan levels 1-4 */
static const unsigned int galaxybook_fan_rpm[] = { 0, 2800, 3300, 3700, 4700 };

/* Hotkey codes, byte 2 of a type 1 packet */
#define GALAXYBOOK_EC_EVENT_SETTINGS	0x01	/* Fn+F1 */
#define GALAXYBOOK_EC_EVENT_KBD_BACKLIGHT	0x09	/* Fn+F9 */
#define GALAXYBOOK_EC_EVENT_BLOCK_RECORDING	0x0a	/* Fn+F10 */
#define GALAXYBOOK_EC_EVENT_PERFORMANCE	0x0b	/* Fn+F11 */

#define GALAXYBOOK_EC_BAT_PRESENT	BIT(0)
#define GALAXYBOOK_EC_AC_PRESENT	BIT(2)
#define GALAXYBOOK_EC_BAT_DISCHARGING	BIT(0)
#define GALAXYBOOK_EC_BAT_CHARGING	BIT(1)

/*
 * The EC interrupt fires on AC adapter changes but was not observed to
 * fire on capacity, voltage or current changes, so also poll the battery.
 */
#define GALAXYBOOK_EC_POLL_INTERVAL	msecs_to_jiffies(10000)

/*
 * The Windows Samsung USB-C driver passes every charger contract to the EC
 * (SecEcSetInputChargeValue and SecEcSetTAInfoWatt). Without it the EC keeps
 * the input limit UEFI left behind, which is only a trickle when no charger
 * was connected at boot.
 */
#define GALAXYBOOK_EC_CMD_INPUT_CURRENT	0x90	/* payload: limit in mA, LE16 */
#define GALAXYBOOK_EC_CMD_ADAPTER_INFO	0x91	/* payload: watts, 100 mV units */
#define GALAXYBOOK_EC_INPUT_MIN_MA	500
#define GALAXYBOOK_EC_INPUT_MAX_MA	5000

/*
 * Extended command 0xe9, as used by the Windows Samsung Settings service (and,
 * through ACPI, by the x86 samsung-galaxybook driver). Payload: function,
 * value. The answer is in the first data byte. A limit of 0 means none.
 */
#define GALAXYBOOK_EC_CMD_POWER_MANAGEMENT	0xe9
#define GALAXYBOOK_EC_CHARGE_LIMIT_SET		0x90
#define GALAXYBOOK_EC_CHARGE_LIMIT_GET		0x91
#define GALAXYBOOK_EC_CHARGE_LIMIT_SUPPORT	0x92
#define GALAXYBOOK_EC_CHARGE_LIMIT_SUPPORTED	0xaa
/* Samsung Settings offers 50-90; some models misbehave below 30. */
#define GALAXYBOOK_EC_CHARGE_LIMIT_MIN		50

struct galaxybook_battery_data {
	int status;
	int present;
	int ac_online;
	int charge_now;
	int charge_full;
	int charge_full_design;
	int voltage_now;
	int voltage_min_design;
	int current_now;
	int cycle_count;
};

struct samsung_galaxybook_ec {
	struct i2c_client *client;
	struct i2c_client *events;
	struct power_supply *battery;
	struct power_supply *ac;
	struct led_classdev kbd_backlight;
	struct input_dev *input;
	int charge_limit;	/* percent, 0 = no limit, -1 = not supported */
	bool profile_ok;	/* the EC accepted a mode at probe */
	int fan_level;		/* last EC fan level, -1 until the EC reports one */
	enum platform_profile_option profile;
	/* Serializes mailbox transactions and cached supply/profile state. */
	struct mutex lock;
	struct galaxybook_battery_data data;
	struct delayed_work poll_work;
	struct notifier_block psy_nb;
	struct work_struct charger_work;
	/* Last contract sent to the EC, 0 if none; protected by lock. */
	unsigned int sent_ma;
	unsigned int sent_mv;
};

struct galaxybook_pd_contract {
	unsigned int ma;
	unsigned int mv;
};

static int galaxybook_ec_read_mailbox(struct i2c_client *client, u16 address,
				     u8 *value)
{
	u8 request[] = { 0x30, 0x00, address >> 8, address & 0xff };
	u8 response[2];
	struct i2c_msg msg[] = {
		{ .addr = client->addr, .len = sizeof(request), .buf = request },
		{ .addr = client->addr, .flags = I2C_M_RD,
		  .len = sizeof(response), .buf = response },
	};
	int ret;

	ret = i2c_transfer(client->adapter, msg, ARRAY_SIZE(msg));
	if (ret != ARRAY_SIZE(msg))
		return ret < 0 ? ret : -EIO;
	if (response[0] != 0x50)
		return -EIO;

	*value = response[1];
	return 0;
}

static int galaxybook_ec_wait_ready(struct i2c_client *client)
{
	u8 command;
	int ret, i;

	/* Wait for the command register to clear. */
	for (i = 0; i < 30; i++) {
		ret = galaxybook_ec_read_mailbox(client, 0xff10, &command);
		if (ret)
			return ret;
		if (!command)
			return 0;

		usleep_range(1000, 2000);
	}

	return -ETIMEDOUT;
}

static int galaxybook_kbd_backlight_set(struct led_classdev *led,
				      enum led_brightness brightness)
{
	struct samsung_galaxybook_ec *ec =
		container_of(led, struct samsung_galaxybook_ec, kbd_backlight);
	u8 select[] = { 0x40, 0x00, 0xf4, 0x80, brightness };
	u8 execute[] = { 0x40, 0x00, 0xff, 0x10, 0xfd };
	int ret;

	guard(mutex)(&ec->lock);

	ret = galaxybook_ec_wait_ready(ec->client);
	if (ret)
		return ret;

	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;

	usleep_range(5000, 6000);

	ret = i2c_master_send(ec->client, execute, sizeof(execute));
	if (ret != sizeof(execute))
		return ret < 0 ? ret : -EIO;

	return galaxybook_ec_wait_ready(ec->client);
}

static int galaxybook_kbd_backlight_read(struct samsung_galaxybook_ec *ec,
				       enum led_brightness *brightness)
{
	u8 select[] = { 0x40, 0x00, 0xf4, 0x80, 0x00 };
	u8 execute[] = { 0x40, 0x00, 0xff, 0x10, 0xfc };
	u8 level;
	int ret;

	guard(mutex)(&ec->lock);

	ret = galaxybook_ec_wait_ready(ec->client);
	if (ret)
		return ret;

	/* Stage two zero bytes before executing the read command. */
	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;

	usleep_range(5000, 6000);

	select[3] = 0x81;
	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;

	usleep_range(5000, 6000);

	ret = i2c_master_send(ec->client, execute, sizeof(execute));
	if (ret != sizeof(execute))
		return ret < 0 ? ret : -EIO;

	ret = galaxybook_ec_wait_ready(ec->client);
	if (ret)
		return ret;

	ret = galaxybook_ec_read_mailbox(ec->client, 0xf480, &level);
	if (ret)
		return ret;
	if (level > ec->kbd_backlight.max_brightness)
		return -EIO;

	*brightness = level;
	return 0;
}

static enum led_brightness galaxybook_kbd_backlight_get(struct led_classdev *led)
{
	struct samsung_galaxybook_ec *ec =
		container_of(led, struct samsung_galaxybook_ec, kbd_backlight);
	enum led_brightness brightness;
	int ret;

	ret = galaxybook_kbd_backlight_read(ec, &brightness);
	if (ret) {
		dev_warn_ratelimited(&ec->client->dev,
				     "failed to read keyboard backlight: %d\n", ret);
		return -EIO;
	}

	return brightness;
}

/* Run an EC extended command that takes a two-byte payload. Caller holds lock. */
static int galaxybook_ec_command(struct samsung_galaxybook_ec *ec, u8 command,
				 u8 data0, u8 data1)
{
	u8 select[] = { 0x40, 0x00, 0xf4, 0x80, data0 };
	u8 execute[] = { 0x40, 0x00, 0xff, 0x10, command };
	int ret;

	ret = galaxybook_ec_wait_ready(ec->client);
	if (ret)
		return ret;

	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;
	usleep_range(5000, 6000);

	select[3] = 0x81;
	select[4] = data1;
	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;
	usleep_range(5000, 6000);

	ret = i2c_master_send(ec->client, execute, sizeof(execute));
	if (ret != sizeof(execute))
		return ret < 0 ? ret : -EIO;

	return galaxybook_ec_wait_ready(ec->client);
}

/* Run a charge limit function and return the EC's answer. Caller holds lock. */
static int galaxybook_charge_limit_query(struct samsung_galaxybook_ec *ec,
					 u8 function)
{
	u8 value;
	int ret;

	ret = galaxybook_ec_command(ec, GALAXYBOOK_EC_CMD_POWER_MANAGEMENT,
				    function, 0);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_mailbox(ec->client, 0xf480, &value);
	return ret ? ret : value;
}

/* Returns the limit in percent, 0 for none. Caller holds lock. */
static int galaxybook_charge_limit_read(struct samsung_galaxybook_ec *ec)
{
	int ret = galaxybook_charge_limit_query(ec, GALAXYBOOK_EC_CHARGE_LIMIT_GET);

	return ret > 100 ? -EIO : ret;
}

static void galaxybook_charge_limit_init(struct samsung_galaxybook_ec *ec)
{
	int ret;

	guard(mutex)(&ec->lock);

	ec->charge_limit = -1;
	ret = galaxybook_charge_limit_query(ec, GALAXYBOOK_EC_CHARGE_LIMIT_SUPPORT);
	if (ret == GALAXYBOOK_EC_CHARGE_LIMIT_SUPPORTED) {
		ret = galaxybook_charge_limit_read(ec);
		if (ret >= 0) {
			ec->charge_limit = ret;
			dev_info(&ec->client->dev, "battery charge limit: %d%%\n",
				 ret ?: 100);
			return;
		}
	}
	dev_info(&ec->client->dev, "battery charge limit not available (%d)\n", ret);
}

static int galaxybook_charge_limit_set(struct samsung_galaxybook_ec *ec, int percent)
{
	int ret;

	if (percent < GALAXYBOOK_EC_CHARGE_LIMIT_MIN || percent > 100)
		return -EINVAL;
	if (percent == 100)
		percent = 0;

	guard(mutex)(&ec->lock);

	if (percent == ec->charge_limit)
		return 0;

	/* Samsung Settings turns an active limit off before changing it. */
	if (percent && ec->charge_limit > 0) {
		ret = galaxybook_ec_command(ec, GALAXYBOOK_EC_CMD_POWER_MANAGEMENT,
					    GALAXYBOOK_EC_CHARGE_LIMIT_SET, 0);
		if (ret)
			return ret;
	}
	ret = galaxybook_ec_command(ec, GALAXYBOOK_EC_CMD_POWER_MANAGEMENT,
				    GALAXYBOOK_EC_CHARGE_LIMIT_SET, percent);
	if (ret)
		return ret;

	/* Report what the EC really uses now. */
	ret = galaxybook_charge_limit_read(ec);
	if (ret < 0)
		return ret;
	ec->charge_limit = ret;
	return ret == percent ? 0 : -EIO;
}

static int galaxybook_pd_contract_find(struct power_supply *psy, void *data)
{
	struct galaxybook_pd_contract *best = data;
	union power_supply_propval val;
	unsigned int mv, ma;

	if (psy->desc->type != POWER_SUPPLY_TYPE_USB_PD)
		return 0;
	if (power_supply_get_property(psy, POWER_SUPPLY_PROP_ONLINE, &val) ||
	    !val.intval)
		return 0;
	if (power_supply_get_property(psy, POWER_SUPPLY_PROP_VOLTAGE_NOW, &val) ||
	    val.intval <= 0)
		return 0;
	mv = val.intval / 1000;
	if (power_supply_get_property(psy, POWER_SUPPLY_PROP_CURRENT_MAX, &val) ||
	    val.intval <= 0)
		return 0;
	ma = val.intval / 1000;

	if ((u64)mv * ma > (u64)best->mv * best->ma) {
		best->mv = mv;
		best->ma = ma;
	}
	return 0;
}

static void galaxybook_charger_work(struct work_struct *work)
{
	struct samsung_galaxybook_ec *ec =
		container_of(work, struct samsung_galaxybook_ec, charger_work);
	struct galaxybook_pd_contract best = {};
	unsigned int ma, watts, decivolts;
	int ret;

	power_supply_for_each_psy(&best, galaxybook_pd_contract_find);

	guard(mutex)(&ec->lock);

	if (!best.ma || best.mv < 4500) {
		/* Detached: send the next contract even if it repeats. */
		ec->sent_ma = 0;
		ec->sent_mv = 0;
		return;
	}
	if (best.ma == ec->sent_ma && best.mv == ec->sent_mv)
		return;

	ma = clamp(best.ma, GALAXYBOOK_EC_INPUT_MIN_MA, GALAXYBOOK_EC_INPUT_MAX_MA);
	watts = min_t(unsigned int, (u64)best.mv * ma / 1000000, 0xff);
	decivolts = min_t(unsigned int, best.mv / 100, 0xff);

	ret = galaxybook_ec_command(ec, GALAXYBOOK_EC_CMD_INPUT_CURRENT,
				    ma & 0xff, ma >> 8);
	if (!ret)
		ret = galaxybook_ec_command(ec, GALAXYBOOK_EC_CMD_ADAPTER_INFO,
					    watts, decivolts);
	if (ret) {
		dev_warn(&ec->client->dev,
			 "failed to set charger input limit: %d\n", ret);
		return;
	}

	ec->sent_ma = best.ma;
	ec->sent_mv = best.mv;
	dev_info(&ec->client->dev, "charger input limit %u mA (%u mV, %u W)\n",
		 ma, best.mv, watts);
}

static int galaxybook_psy_notify(struct notifier_block *nb,
				 unsigned long event, void *data)
{
	struct samsung_galaxybook_ec *ec =
		container_of(nb, struct samsung_galaxybook_ec, psy_nb);
	struct power_supply *psy = data;

	if (event == PSY_EVENT_PROP_CHANGED &&
	    psy->desc->type == POWER_SUPPLY_TYPE_USB_PD)
		schedule_work(&ec->charger_work);

	return NOTIFY_OK;
}

static void galaxybook_psy_unregister(void *data)
{
	struct samsung_galaxybook_ec *ec = data;

	power_supply_unreg_notifier(&ec->psy_nb);
	cancel_work_sync(&ec->charger_work);
}

static int galaxybook_ec_read_byte(struct i2c_client *client, u8 reg, u8 *value)
{
	u8 select[] = { 0x40, 0x00, 0xf4, 0x80, reg };
	u8 execute[] = { 0x40, 0x00, 0xff, 0x10, 0x88 };
	int ret;

	ret = i2c_master_send(client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;

	usleep_range(5000, 6000);

	ret = i2c_master_send(client, execute, sizeof(execute));
	if (ret != sizeof(execute))
		return ret < 0 ? ret : -EIO;

	usleep_range(5000, 6000);

	return galaxybook_ec_read_mailbox(client, 0xf480, value);
}

static int galaxybook_ec_read_word(struct i2c_client *client, u8 reg,
				   unsigned int offset, int *value)
{
	u8 low, high;
	int ret;

	ret = galaxybook_ec_read_byte(client, reg + offset, &high);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_byte(client, reg + offset + 1, &low);
	if (ret)
		return ret;

	*value = (high << 8) | low;
	return 0;
}

static int galaxybook_battery_refresh(struct samsung_galaxybook_ec *ec,
				      struct galaxybook_battery_data *data)
{
	struct i2c_client *client = ec->client;
	u8 flags, state;
	int current_ma;
	int ret;

	ret = galaxybook_ec_read_byte(client, GALAXYBOOK_EC_FLAGS, &flags);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_byte(client, GALAXYBOOK_EC_BAT_STATUS, &state);
	if (ret)
		return ret;

	data->present = !!(flags & GALAXYBOOK_EC_BAT_PRESENT);
	data->ac_online = !!(flags & GALAXYBOOK_EC_AC_PRESENT);

	/* BATC._BST reads the upper big-endian word of B1RR. */
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_REMAINING, 2,
				      &data->charge_now);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_BAT_VOLTAGE, 2,
				      &data->voltage_now);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_BAT_VOLTAGE, 0,
				      &current_ma);
	if (ret)
		return ret;
	/* BATC._BIX reads design capacity from the lower word of B1AF. */
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_CAPACITY, 0,
				      &data->charge_full_design);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_CAPACITY, 2,
				      &data->charge_full);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_DESIGN_VOLTAGE, 0,
				      &data->voltage_min_design);
	if (ret)
		return ret;
	ret = galaxybook_ec_read_word(client, GALAXYBOOK_EC_CYCLES, 0,
				      &data->cycle_count);
	if (ret)
		return ret;

	/* Unknown EC values match BATC._BST/_BIX's 0xffff sentinel. */
	if (data->charge_now == 0xffff)
		data->charge_now = -1;
	if (data->charge_full_design == 0xffff)
		data->charge_full_design = -1;
	if (data->charge_full == 0xffff)
		data->charge_full = -1;
	if (data->voltage_now == 0xffff)
		data->voltage_now = -1;
	if (data->voltage_min_design == 0xffff)
		data->voltage_min_design = -1;
	if (current_ma == 0xffff)
		current_ma = -1;
	if (data->cycle_count == 0xffff)
		data->cycle_count = -1;

	/*
	 * Bit 3 of the status byte was observed set while charging (0x0a),
	 * discharging (0x09) and idle on AC (0x08), so it does not indicate a
	 * full battery. Report full only once the charge reaches charge_full;
	 * an idle battery below that, such as one held at a charge limit, is
	 * not charging.
	 */
	if (state & GALAXYBOOK_EC_BAT_CHARGING)
		data->status = POWER_SUPPLY_STATUS_CHARGING;
	else if (state & GALAXYBOOK_EC_BAT_DISCHARGING)
		data->status = POWER_SUPPLY_STATUS_DISCHARGING;
	else if (data->charge_now >= 0 && data->charge_full > 0 &&
		 data->charge_now >= data->charge_full)
		data->status = POWER_SUPPLY_STATUS_FULL;
	else
		data->status = POWER_SUPPLY_STATUS_NOT_CHARGING;

	if (current_ma >= 0) {
		current_ma = abs((s16)current_ma);
		if (data->status == POWER_SUPPLY_STATUS_DISCHARGING)
			current_ma = -current_ma;
	}

	data->current_now = current_ma;

	/* EC units are mAh, mV and mA; power_supply uses micro units. */
	if (data->charge_now >= 0)
		data->charge_now *= 1000;
	if (data->charge_full >= 0)
		data->charge_full *= 1000;
	if (data->charge_full_design >= 0)
		data->charge_full_design *= 1000;
	if (data->voltage_now >= 0)
		data->voltage_now *= 1000;
	if (data->voltage_min_design >= 0)
		data->voltage_min_design *= 1000;
	if (current_ma != -1)
		data->current_now *= 1000;

	return 0;
}

static enum power_supply_property galaxybook_battery_properties[] = {
	POWER_SUPPLY_PROP_STATUS,
	POWER_SUPPLY_PROP_PRESENT,
	POWER_SUPPLY_PROP_TECHNOLOGY,
	POWER_SUPPLY_PROP_CAPACITY,
	POWER_SUPPLY_PROP_CHARGE_NOW,
	POWER_SUPPLY_PROP_CHARGE_FULL,
	POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN,
	POWER_SUPPLY_PROP_VOLTAGE_NOW,
	POWER_SUPPLY_PROP_VOLTAGE_MIN_DESIGN,
	POWER_SUPPLY_PROP_CURRENT_NOW,
	POWER_SUPPLY_PROP_CYCLE_COUNT,
	POWER_SUPPLY_PROP_MODEL_NAME,
	/* Last: left out when the EC has no charge limit. */
	POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD,
};

static int galaxybook_battery_get_property(struct power_supply *psy,
					   enum power_supply_property prop,
					   union power_supply_propval *val)
{
	struct samsung_galaxybook_ec *ec = power_supply_get_drvdata(psy);
	const struct galaxybook_battery_data *data = &ec->data;
	int value;

	guard(mutex)(&ec->lock);

	switch (prop) {
	case POWER_SUPPLY_PROP_STATUS:
		value = data->status;
		break;
	case POWER_SUPPLY_PROP_PRESENT:
		value = data->present;
		break;
	case POWER_SUPPLY_PROP_TECHNOLOGY:
		value = POWER_SUPPLY_TECHNOLOGY_LION;
		break;
	case POWER_SUPPLY_PROP_CAPACITY:
		if (data->charge_now < 0 || data->charge_full <= 0)
			return -ENODATA;
		value = clamp(100 * (data->charge_now / 1000) /
			      (data->charge_full / 1000), 0, 100);
		break;
	case POWER_SUPPLY_PROP_CHARGE_NOW:
		value = data->charge_now;
		break;
	case POWER_SUPPLY_PROP_CHARGE_FULL:
		value = data->charge_full;
		break;
	case POWER_SUPPLY_PROP_CHARGE_FULL_DESIGN:
		value = data->charge_full_design;
		break;
	case POWER_SUPPLY_PROP_VOLTAGE_NOW:
		value = data->voltage_now;
		break;
	case POWER_SUPPLY_PROP_VOLTAGE_MIN_DESIGN:
		value = data->voltage_min_design;
		break;
	case POWER_SUPPLY_PROP_CURRENT_NOW:
		value = data->current_now;
		break;
	case POWER_SUPPLY_PROP_CYCLE_COUNT:
		value = data->cycle_count;
		break;
	case POWER_SUPPLY_PROP_MODEL_NAME:
		val->strval = "Samsung Galaxy Book Battery";
		return 0;
	case POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD:
		if (ec->charge_limit < 0)
			return -ENODATA;
		value = ec->charge_limit ?: 100;
		break;
	default:
		return -EINVAL;
	}

	/* Negative current is valid while discharging; -1 marks unknown data. */
	if (value < 0 && (prop != POWER_SUPPLY_PROP_CURRENT_NOW || value == -1))
		return -ENODATA;

	val->intval = value;
	return 0;
}

static int galaxybook_battery_set_property(struct power_supply *psy,
					   enum power_supply_property prop,
					   const union power_supply_propval *val)
{
	struct samsung_galaxybook_ec *ec = power_supply_get_drvdata(psy);
	int ret;

	if (prop != POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD)
		return -EINVAL;

	ret = galaxybook_charge_limit_set(ec, val->intval);
	if (!ret)
		power_supply_changed(psy);
	return ret;
}

static int galaxybook_battery_property_is_writeable(struct power_supply *psy,
						    enum power_supply_property prop)
{
	return prop == POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD;
}

static int galaxybook_ac_get_property(struct power_supply *psy,
				      enum power_supply_property prop,
				      union power_supply_propval *val)
{
	struct samsung_galaxybook_ec *ec = power_supply_get_drvdata(psy);

	guard(mutex)(&ec->lock);
	switch (prop) {
	case POWER_SUPPLY_PROP_ONLINE:
		val->intval = ec->data.ac_online;
		return 0;
	case POWER_SUPPLY_PROP_MODEL_NAME:
		val->strval = "Samsung Galaxy Book AC Adapter";
		return 0;
	default:
		return -EINVAL;
	}
}

static enum power_supply_property galaxybook_ac_properties[] = {
	POWER_SUPPLY_PROP_ONLINE,
	POWER_SUPPLY_PROP_MODEL_NAME,
};

static const struct power_supply_desc galaxybook_battery_desc = {
	.name = "samsung-galaxybook-battery",
	.type = POWER_SUPPLY_TYPE_BATTERY,
	.properties = galaxybook_battery_properties,
	.num_properties = ARRAY_SIZE(galaxybook_battery_properties),
	.get_property = galaxybook_battery_get_property,
	.set_property = galaxybook_battery_set_property,
	.property_is_writeable = galaxybook_battery_property_is_writeable,
};

static const struct power_supply_desc galaxybook_battery_no_limit_desc = {
	.name = "samsung-galaxybook-battery",
	.type = POWER_SUPPLY_TYPE_BATTERY,
	.properties = galaxybook_battery_properties,
	.num_properties = ARRAY_SIZE(galaxybook_battery_properties) - 1,
	.get_property = galaxybook_battery_get_property,
};

static const struct power_supply_desc galaxybook_ac_desc = {
	.name = "samsung-galaxybook-ac",
	.type = POWER_SUPPLY_TYPE_MAINS,
	.properties = galaxybook_ac_properties,
	.num_properties = ARRAY_SIZE(galaxybook_ac_properties),
	.get_property = galaxybook_ac_get_property,
};

static int galaxybook_profile_set(struct device *dev,
				 enum platform_profile_option profile)
{
	struct samsung_galaxybook_ec *ec = dev_get_drvdata(dev);
	u8 select[] = { 0x40, 0x00, 0xf4, 0x80, 0x80 };
	u8 execute[] = { 0x40, 0x00, 0xff, 0x10, 0xee };
	u8 mode;
	int ret;

	/* The Galaxy Book4 Edge ACPI PRF3 method maps Optimized to EC auto mode (0). */
	switch (profile) {
	case PLATFORM_PROFILE_QUIET:
		mode = 0x0a;
		break;
	case PLATFORM_PROFILE_BALANCED:
		mode = 0x00;
		break;
	case PLATFORM_PROFILE_PERFORMANCE:
		mode = 0x15;
		break;
	default:
		return -EINVAL;
	}

	guard(mutex)(&ec->lock);

	ret = galaxybook_ec_wait_ready(ec->client);
	if (ret)
		return ret;

	/* PRF3 issues extended command 0xee with payload [0x80, mode]. */
	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;
	usleep_range(5000, 6000);

	select[3] = 0x81;
	select[4] = mode;
	ret = i2c_master_send(ec->client, select, sizeof(select));
	if (ret != sizeof(select))
		return ret < 0 ? ret : -EIO;
	usleep_range(5000, 6000);

	ret = i2c_master_send(ec->client, execute, sizeof(execute));
	if (ret != sizeof(execute))
		return ret < 0 ? ret : -EIO;

	ret = galaxybook_ec_wait_ready(ec->client);
	if (!ret)
		ec->profile = profile;
	return ret;
}

/* performance_mode values, in Fn+F11 order */
static const char * const galaxybook_profile_names[] = {
	"quiet", "balanced", "performance",
};
static const enum platform_profile_option galaxybook_profiles[] = {
	PLATFORM_PROFILE_QUIET, PLATFORM_PROFILE_BALANCED,
	PLATFORM_PROFILE_PERFORMANCE,
};

static int galaxybook_profile_index(enum platform_profile_option profile)
{
	int i;

	for (i = 0; i < ARRAY_SIZE(galaxybook_profiles); i++)
		if (galaxybook_profiles[i] == profile)
			return i;
	return -1;
}

/* Fn+F11 order: quiet -> balanced -> performance -> quiet */
static enum platform_profile_option
galaxybook_profile_next(enum platform_profile_option profile)
{
	int i = galaxybook_profile_index(profile);

	return galaxybook_profiles[(i + 1) % ARRAY_SIZE(galaxybook_profiles)];
}

/* No EC getter exists: this is the last mode the EC accepted. */
static ssize_t performance_mode_show(struct device *dev,
				     struct device_attribute *attr, char *buf)
{
	struct samsung_galaxybook_ec *ec = dev_get_drvdata(dev);
	int i;

	scoped_guard(mutex, &ec->lock)
		i = galaxybook_profile_index(ec->profile);
	return sysfs_emit(buf, "%s\n", i < 0 ? "unknown" : galaxybook_profile_names[i]);
}

static ssize_t performance_mode_store(struct device *dev,
				      struct device_attribute *attr,
				      const char *buf, size_t count)
{
	enum platform_profile_option profile;
	int ret;

	ret = sysfs_match_string(galaxybook_profile_names, buf);
	if (ret < 0)
		return ret;
	profile = galaxybook_profiles[ret];

	ret = galaxybook_profile_set(dev, profile);
	if (ret)
		return ret;
	sysfs_notify(&dev->kobj, NULL, "performance_mode");
	return count;
}
static DEVICE_ATTR_RW(performance_mode);

static ssize_t performance_mode_choices_show(struct device *dev,
					     struct device_attribute *attr,
					     char *buf)
{
	return sysfs_emit(buf, "quiet balanced performance\n");
}
static DEVICE_ATTR_RO(performance_mode_choices);

static struct attribute *galaxybook_ec_attrs[] = {
	&dev_attr_performance_mode.attr,
	&dev_attr_performance_mode_choices.attr,
	NULL
};
ATTRIBUTE_GROUPS(galaxybook_ec);

static umode_t galaxybook_hwmon_is_visible(const void *data,
					   enum hwmon_sensor_types type,
					   u32 attr, int channel)
{
	return 0444;
}

static int galaxybook_hwmon_read(struct device *dev,
				 enum hwmon_sensor_types type, u32 attr,
				 int channel, long *val)
{
	struct samsung_galaxybook_ec *ec = dev_get_drvdata(dev);
	int level = READ_ONCE(ec->fan_level);

	if (level < 0)
		return -ENODATA;	/* no fan event from the EC yet */
	*val = galaxybook_fan_rpm[level];
	return 0;
}

static int galaxybook_hwmon_read_string(struct device *dev,
					enum hwmon_sensor_types type, u32 attr,
					int channel, const char **str)
{
	*str = "EC fan (level)";
	return 0;
}

static const struct hwmon_ops galaxybook_hwmon_ops = {
	.is_visible = galaxybook_hwmon_is_visible,
	.read = galaxybook_hwmon_read,
	.read_string = galaxybook_hwmon_read_string,
};

static const struct hwmon_channel_info * const galaxybook_hwmon_info[] = {
	HWMON_CHANNEL_INFO(fan, HWMON_F_INPUT | HWMON_F_LABEL),
	NULL
};

static const struct hwmon_chip_info galaxybook_hwmon_chip = {
	.ops = &galaxybook_hwmon_ops,
	.info = galaxybook_hwmon_info,
};

static bool galaxybook_ec_handle_event(struct samsung_galaxybook_ec *ec)
{
	u8 event[12];
	unsigned int brightness;
	int ret;

	if (!ec->events)
		return false;

	/* Read one event packet without a preceding command write. */
	ret = i2c_master_recv(ec->events, event, sizeof(event));
	if (ret != sizeof(event)) {
		dev_warn_ratelimited(&ec->client->dev,
				     "EC event read failed: %d\n",
				     ret < 0 ? ret : -EIO);
		return false;
	}

	dev_dbg(&ec->client->dev, "EC event: %*ph\n", (int)sizeof(event), event);

	if (event[0] == GALAXYBOOK_EC_EVENT_TYPE_FAN) {
		/* FAN0._FST treats level 5 as 4 */
		WRITE_ONCE(ec->fan_level, min_t(int, event[2], 4));
		return true;
	}

	if (event[0] != GALAXYBOOK_EC_EVENT_TYPE_HOTKEY)
		return false;

	/*
	 * Fn+F10 carries no on/off state (byte 4 is always 1), so leave the
	 * state to userspace: desktops mute the microphone and show an
	 * on-screen indicator for KEY_MICMUTE.
	 */
	if (event[2] == GALAXYBOOK_EC_EVENT_BLOCK_RECORDING) {
		if (ec->input) {
			input_report_key(ec->input, KEY_MICMUTE, 1);
			input_sync(ec->input);
			input_report_key(ec->input, KEY_MICMUTE, 0);
			input_sync(ec->input);
		}
		return true;
	}

	/*
	 * Fn+F1 opens Samsung Settings on Windows. KEY_PROG1 rather than
	 * KEY_CONFIG, which desktops already bind to their own settings app.
	 */
	if (event[2] == GALAXYBOOK_EC_EVENT_SETTINGS) {
		if (ec->input) {
			input_report_key(ec->input, KEY_PROG1, 1);
			input_sync(ec->input);
			input_report_key(ec->input, KEY_PROG1, 0);
			input_sync(ec->input);
		}
		return true;
	}

	if (event[2] == GALAXYBOOK_EC_EVENT_PERFORMANCE) {
		if (ec->profile_ok) {
			enum platform_profile_option next;

			scoped_guard(mutex, &ec->lock)
				next = galaxybook_profile_next(ec->profile);
			ret = galaxybook_profile_set(&ec->client->dev, next);
			if (ret)
				dev_warn_ratelimited(&ec->client->dev,
						     "failed to set performance mode: %d\n", ret);
			else
				sysfs_notify(&ec->client->dev.kobj, NULL,
					     "performance_mode");
		}
		return true;
	}

	if (event[2] == GALAXYBOOK_EC_EVENT_KBD_BACKLIGHT) {
		if (ec->kbd_backlight.dev) {
			brightness = (ec->kbd_backlight.brightness + 1) %
				     (ec->kbd_backlight.max_brightness + 1);
			ret = led_set_brightness_sync(&ec->kbd_backlight, brightness);
			if (ret)
				dev_warn_ratelimited(&ec->client->dev,
						     "failed to set keyboard backlight: %d\n", ret);
			else
				led_classdev_notify_brightness_hw_changed(&ec->kbd_backlight,
									 brightness);
		}
		return true;
	}

	return false;
}

static void galaxybook_ec_update(struct samsung_galaxybook_ec *ec)
{
	struct galaxybook_battery_data data = {};
	bool changed = false;
	int ret;

	scoped_guard(mutex, &ec->lock) {
		ret = galaxybook_battery_refresh(ec, &data);
		if (ret) {
			dev_warn_ratelimited(&ec->client->dev,
					     "EC read failed: %d\n", ret);
		} else {
			changed = memcmp(&ec->data, &data, sizeof(data));
			ec->data = data;
		}
	}

	if (!ret && changed) {
		power_supply_changed(ec->battery);
		power_supply_changed(ec->ac);
	}
}

static void galaxybook_ec_poll_work(struct work_struct *work)
{
	struct samsung_galaxybook_ec *ec =
		container_of(to_delayed_work(work), struct samsung_galaxybook_ec,
			     poll_work);

	galaxybook_ec_update(ec);
	queue_delayed_work(system_freezable_wq, &ec->poll_work,
			   GALAXYBOOK_EC_POLL_INTERVAL);
}

static irqreturn_t galaxybook_ec_irq_thread(int irq, void *ptr)
{
	struct samsung_galaxybook_ec *ec = ptr;

	if (galaxybook_ec_handle_event(ec))
		return IRQ_HANDLED;

	galaxybook_ec_update(ec);

	return IRQ_HANDLED;
}

static int samsung_galaxybook_ec_probe(struct i2c_client *client)
{
	struct power_supply_config cfg = {};
	struct samsung_galaxybook_ec *ec;
	struct device_node *node, *bus;
	struct i2c_adapter *adapter;
	u32 address;
	int ret;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_I2C))
		return dev_err_probe(&client->dev, -EOPNOTSUPP,
				     "adapter lacks combined I2C transfers\n");
	if (!client->irq)
		return dev_err_probe(&client->dev, -EINVAL,
				     "EC interrupt is required\n");

	ec = devm_kzalloc(&client->dev, sizeof(*ec), GFP_KERNEL);
	if (!ec)
		return -ENOMEM;

	ec->client = client;
	ec->fan_level = -1;
	mutex_init(&ec->lock);

	ret = galaxybook_battery_refresh(ec, &ec->data);
	if (ret)
		return dev_err_probe(&client->dev, ret, "failed to read EC battery\n");
	galaxybook_charge_limit_init(ec);

	cfg.drv_data = ec;
	cfg.fwnode = dev_fwnode(&client->dev);
	ec->battery = devm_power_supply_register(&client->dev,
						  ec->charge_limit < 0 ?
						  &galaxybook_battery_no_limit_desc :
						  &galaxybook_battery_desc, &cfg);
	if (IS_ERR(ec->battery))
		return dev_err_probe(&client->dev, PTR_ERR(ec->battery),
				     "failed to register battery\n");

	ec->ac = devm_power_supply_register(&client->dev, &galaxybook_ac_desc,
					     &cfg);
	if (IS_ERR(ec->ac))
		return dev_err_probe(&client->dev, PTR_ERR(ec->ac),
				     "failed to register AC supply\n");

	ec->kbd_backlight.name = "samsung-galaxybook::kbd_backlight";
	ec->kbd_backlight.max_brightness = 3;
	ec->kbd_backlight.brightness_set_blocking = galaxybook_kbd_backlight_set;
	ec->kbd_backlight.brightness_get = galaxybook_kbd_backlight_get;
	ec->kbd_backlight.flags = LED_CORE_SUSPENDRESUME | LED_BRIGHT_HW_CHANGED;

	ret = galaxybook_kbd_backlight_read(ec, &ec->kbd_backlight.brightness);
	if (!ret) {
		ret = devm_led_classdev_register(&client->dev, &ec->kbd_backlight);
		if (ret)
			return dev_err_probe(&client->dev, ret,
					     "failed to register keyboard backlight\n");
	}

	node = of_parse_phandle(client->dev.of_node, "samsung,event-interface", 0);
	if (node) {
		ret = of_property_read_u32(node, "reg", &address);
		bus = of_get_parent(node);
		of_node_put(node);
		if (ret || address > 0x7f) {
			of_node_put(bus);
			return dev_err_probe(&client->dev, -EINVAL,
					     "invalid EC event address\n");
		}

		adapter = of_get_i2c_adapter_by_node(bus);
		of_node_put(bus);
		if (!adapter)
			return dev_err_probe(&client->dev, -EPROBE_DEFER,
					     "EC event bus is not ready\n");

		if (!i2c_check_functionality(adapter, I2C_FUNC_I2C)) {
			i2c_put_adapter(adapter);
			return dev_err_probe(&client->dev, -EOPNOTSUPP,
					     "event adapter lacks I2C transfers\n");
		}

		ec->events = devm_i2c_new_dummy_device(&client->dev, adapter, address);
        if (IS_ERR(ec->events)) {
            dev_warn(&client->dev, "failed to initialize EC event interface\n");
            ec->events = NULL;
        }
	}

	ec->input = devm_input_allocate_device(&client->dev);
	if (!ec->input)
		return -ENOMEM;
	ec->input->name = "Samsung Galaxy Book EC hotkeys";
	ec->input->phys = "samsung-galaxybook-ec/input0";
	ec->input->id.bustype = BUS_I2C;
	input_set_capability(ec->input, EV_KEY, KEY_MICMUTE);
	input_set_capability(ec->input, EV_KEY, KEY_PROG1);
	ret = input_register_device(ec->input);
	if (ret)
		return dev_err_probe(&client->dev, ret,
				     "failed to register hotkey input device\n");

	i2c_set_clientdata(client, ec);

	if (ec->events) {
		struct device *hwmon;

		hwmon = devm_hwmon_device_register_with_info(&client->dev,
							     "samsung_galaxybook_ec",
							     ec, &galaxybook_hwmon_chip,
							     NULL);
		if (IS_ERR(hwmon))
			dev_warn(&client->dev, "fan speed unavailable: %ld\n",
				 PTR_ERR(hwmon));
	}

	/* Establish a known fan policy before exposing the cached profile. */
	ret = galaxybook_profile_set(&client->dev, PLATFORM_PROFILE_BALANCED);
	if (!ret)
		ec->profile_ok = true;
	else
		dev_warn(&client->dev, "performance modes unavailable: %d\n", ret);
	ret = devm_request_threaded_irq(&client->dev, client->irq, NULL,
					galaxybook_ec_irq_thread, IRQF_ONESHOT,
					dev_name(&client->dev), ec);
	if (ret)
		return ret;

	ret = devm_delayed_work_autocancel(&client->dev, &ec->poll_work,
					   galaxybook_ec_poll_work);
	if (ret)
		return ret;

	queue_delayed_work(system_freezable_wq, &ec->poll_work,
			   GALAXYBOOK_EC_POLL_INTERVAL);

	INIT_WORK(&ec->charger_work, galaxybook_charger_work);
	ec->psy_nb.notifier_call = galaxybook_psy_notify;
	ret = power_supply_reg_notifier(&ec->psy_nb);
	if (ret)
		return ret;
	ret = devm_add_action_or_reset(&client->dev, galaxybook_psy_unregister, ec);
	if (ret)
		return ret;

	/* Pick up a charger that negotiated before this driver probed. */
	schedule_work(&ec->charger_work);
	return 0;
}

static int samsung_galaxybook_ec_resume(struct device *dev)
{
	struct samsung_galaxybook_ec *ec = dev_get_drvdata(dev);

	/* The EC may have reset the input limit while suspended. */
	scoped_guard(mutex, &ec->lock) {
		ec->sent_ma = 0;
		ec->sent_mv = 0;
	}
	schedule_work(&ec->charger_work);

	/* Put the charge limit back if the EC lost it. */
	scoped_guard(mutex, &ec->lock) {
		if (ec->charge_limit >= 0) {
			int limit = galaxybook_charge_limit_read(ec);

			if (limit >= 0 && limit != ec->charge_limit &&
			    galaxybook_ec_command(ec, GALAXYBOOK_EC_CMD_POWER_MANAGEMENT,
						  GALAXYBOOK_EC_CHARGE_LIMIT_SET,
						  ec->charge_limit))
				dev_warn(dev, "failed to restore the charge limit\n");
		}
	}

	/* Re-send the chosen fan/performance mode in case the EC reset it. */
	if (ec->profile_ok) {
		enum platform_profile_option profile;

		scoped_guard(mutex, &ec->lock)
			profile = ec->profile;
		if (galaxybook_profile_set(dev, profile))
			dev_warn(dev, "failed to restore performance mode\n");
	}
	return 0;
}

static DEFINE_SIMPLE_DEV_PM_OPS(samsung_galaxybook_ec_pm, NULL,
				samsung_galaxybook_ec_resume);

static const struct of_device_id samsung_galaxybook_ec_of_match[] = {
	{ .compatible = "samsung,galaxybook4-edge-ec" },
	{}
};
MODULE_DEVICE_TABLE(of, samsung_galaxybook_ec_of_match);

static struct i2c_driver samsung_galaxybook_ec_driver = {
	.driver = {
		.name = "samsung-galaxybook-ec",
		.of_match_table = samsung_galaxybook_ec_of_match,
		.pm = pm_sleep_ptr(&samsung_galaxybook_ec_pm),
		.dev_groups = galaxybook_ec_groups,
	},
	.probe = samsung_galaxybook_ec_probe,
};
module_i2c_driver(samsung_galaxybook_ec_driver);

MODULE_DESCRIPTION("Samsung Galaxy Book embedded controller");
MODULE_LICENSE("Dual BSD/GPL");
