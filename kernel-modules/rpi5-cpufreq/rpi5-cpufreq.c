// SPDX-License-Identifier: GPL-2.0
/*
 * cpufreq driver for the Raspberry Pi 5 when it is described by ACPI.
 *
 * On a devicetree boot the ARM clock is driven through the VideoCore
 * firmware by raspberrypi-clk and cpufreq-dt, which need OF nodes for the
 * mailbox, the firmware and the clock. None of that binds under ACPI, so this
 * driver talks to the firmware property mailbox directly: it reads the ARM
 * clock's range once and then sets the clock as the governor asks, with the
 * same protocol and requests as those drivers. The request buffer must sit in
 * the first GiB (the DMA zone here spans 4 GiB, so ask the page allocator for
 * the lowest free page) and is addressed through the VideoCore's uncached alias,
 * as the firmware's own UEFI driver does. The only other mailbox user after boot is
 * the UEFI runtime RTC service; a transaction that collides with it fails and
 * is retried.
 */

#include <linux/arch_topology.h>
#include <linux/cpufreq.h>
#include <linux/cpumask.h>
#include <linux/dma-mapping.h>
#include <linux/gfp.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/kernel.h>
#include <linux/mm.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/sizes.h>
#include <linux/time64.h>

/* BCM2835-style mailbox registers: reply FIFO at 0x00, request FIFO at 0x20. */
#define MAIL0_RD		0x00
#define MAIL0_STA		0x18
#define MAIL1_WRT		0x20
#define MAIL1_STA		0x38
#define MS_FULL			BIT(31)
#define MS_EMPTY		BIT(30)

#define MBOX_CHAN_PROPERTY	8
#define MBOX_MSG(chan, addr)	(((addr) & ~0xf) | ((chan) & 0xf))

#define FW_STATUS_SUCCESS	0x80000000
#define FW_GET_CLOCK_RATE	0x00030002
#define FW_GET_MAX_CLOCK_RATE	0x00030004
#define FW_GET_MIN_CLOCK_RATE	0x00030007
#define FW_SET_CLOCK_RATE	0x00038002
#define FW_ARM_CLK_ID		3

/* One request: buffer header, one clock tag {id, rate, disable_turbo}, end tag. */
#define REQ_WORDS		9

#define STEP_KHZ		100000

/* The VideoCore's uncached alias of the first GiB of memory. */
#define VC_UNCACHED_ALIAS	0xc0000000

struct rpi5_cpufreq {
	struct device *dev;
	void __iomem *mbox;
	struct page *page;
	__le32 *buf;
	dma_addr_t bus;
	u32 alias;
	struct mutex lock;
	struct cpufreq_frequency_table *table;
};

static struct rpi5_cpufreq *rpi5;

static unsigned int floor_khz;
module_param(floor_khz, uint, 0444);
MODULE_PARM_DESC(floor_khz,
		 "Offer rates down to this (kHz) instead of the firmware's minimum; the firmware may clamp them");

/* Sleeps: called from cpufreq's process-context callbacks only. */
static int rpi5_clk_property(u32 tag, u32 *rate)
{
	struct rpi5_cpufreq *c = rpi5;
	u32 stat, msg = 0, status = 0;
	int ret = -EIO;
	int try, i;

	mutex_lock(&c->lock);

	for (try = 0; try < 4; try++) {
		/* Discard stale replies. */
		for (i = 0; i < 16 && !(readl(c->mbox + MAIL0_STA) & MS_EMPTY); i++)
			readl(c->mbox + MAIL0_RD);

		c->buf[0] = cpu_to_le32(REQ_WORDS * 4);
		c->buf[1] = cpu_to_le32(0);
		c->buf[2] = cpu_to_le32(tag);
		c->buf[3] = cpu_to_le32(12);
		c->buf[4] = cpu_to_le32(0);
		c->buf[5] = cpu_to_le32(FW_ARM_CLK_ID);
		c->buf[6] = cpu_to_le32(*rate);
		c->buf[7] = cpu_to_le32(0);
		c->buf[8] = cpu_to_le32(0);
		dma_sync_single_for_device(c->dev, c->bus, PAGE_SIZE,
					   DMA_BIDIRECTIONAL);

		ret = readl_poll_timeout(c->mbox + MAIL1_STA, stat,
					 !(stat & MS_FULL), 10, 10000);
		if (ret)
			continue;

		writel(MBOX_MSG(MBOX_CHAN_PROPERTY, c->bus | c->alias),
		       c->mbox + MAIL1_WRT);

		ret = readl_poll_timeout(c->mbox + MAIL0_STA, stat,
					 !(stat & MS_EMPTY), 10, 100000);
		if (ret)
			continue;

		msg = readl(c->mbox + MAIL0_RD);
		dma_sync_single_for_cpu(c->dev, c->bus, PAGE_SIZE,
					DMA_BIDIRECTIONAL);
		status = le32_to_cpu(c->buf[1]);
		if ((msg & 0xf) != MBOX_CHAN_PROPERTY ||
		    status != FW_STATUS_SUCCESS) {
			ret = -EIO;
			/*
			 * An untouched buffer means the firmware read it
			 * somewhere else: try the other address form.
			 */
			if (status == 0)
				c->alias ^= VC_UNCACHED_ALIAS;
			continue;
		}

		*rate = le32_to_cpu(c->buf[6]);
		ret = 0;
		break;
	}

	if (ret)
		dev_err_ratelimited(c->dev,
				    "mailbox request %#x failed: %d (reply %#x, status %#x, buffer %pad, alias %#x)\n",
				    tag, ret, msg, status, &c->bus, c->alias);

	mutex_unlock(&c->lock);
	return ret;
}

static int rpi5_cpufreq_target_index(struct cpufreq_policy *policy,
				     unsigned int index)
{
	u32 want = rpi5->table[index].frequency * 1000;
	u32 rate = want;
	int ret;

	ret = rpi5_clk_property(FW_SET_CLOCK_RATE, &rate);
	if (!ret && rate != want)
		dev_warn_once(rpi5->dev, "asked for %u Hz, the firmware set %u Hz\n",
			      want, rate);

	return ret;
}

static unsigned int rpi5_cpufreq_get(unsigned int cpu)
{
	u32 rate = 0;

	if (rpi5_clk_property(FW_GET_CLOCK_RATE, &rate))
		return 0;

	return rate / 1000;
}

static int rpi5_cpufreq_init(struct cpufreq_policy *policy)
{
	/* The four cores share the one ARM clock. */
	cpumask_copy(policy->cpus, cpu_possible_mask);
	cpufreq_generic_init(policy, rpi5->table, NSEC_PER_MSEC);

	return 0;
}

static struct cpufreq_driver rpi5_cpufreq_driver = {
	.name		= "rpi5-cpufreq",
	.flags		= CPUFREQ_CONST_LOOPS,
	.verify		= cpufreq_generic_frequency_table_verify,
	.target_index	= rpi5_cpufreq_target_index,
	.get		= rpi5_cpufreq_get,
	.init		= rpi5_cpufreq_init,
};

/*
 * Take the request buffer from the lowest free page of the DMA zone: the page
 * allocator hands out high addresses first, which the VideoCore can't reach,
 * but alloc_contig_pages() scans a zone upwards from its start.
 */
static int rpi5_alloc_buffer(struct rpi5_cpufreq *c)
{
	struct device *dev = c->dev;

	c->page = alloc_contig_pages(1, GFP_KERNEL | GFP_DMA, numa_node_id(), NULL);
	if (!c->page) {
		dev_err(dev, "no free page in the DMA zone\n");
		return -ENOMEM;
	}
	c->buf = page_address(c->page);
	memset(c->buf, 0, PAGE_SIZE);

	c->bus = dma_map_single(dev, c->buf, PAGE_SIZE, DMA_BIDIRECTIONAL);
	if (dma_mapping_error(dev, c->bus)) {
		free_contig_range(page_to_pfn(c->page), 1);
		dev_err(dev, "cannot map the request buffer\n");
		return -ENOMEM;
	}

	if (c->bus + PAGE_SIZE > SZ_1G) {
		dev_err(dev, "request buffer at %pad is outside the first GiB\n",
			&c->bus);
		dma_unmap_single(dev, c->bus, PAGE_SIZE, DMA_BIDIRECTIONAL);
		free_contig_range(page_to_pfn(c->page), 1);
		return -ENOMEM;
	}

	return 0;
}

static void rpi5_free_buffer(void *data)
{
	struct rpi5_cpufreq *c = data;

	dma_unmap_single(c->dev, c->bus, PAGE_SIZE, DMA_BIDIRECTIONAL);
	free_contig_range(page_to_pfn(c->page), 1);
}

static int rpi5_cpufreq_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct rpi5_cpufreq *c;
	u32 min_hz = 0, max_hz = 0;
	unsigned int min_khz, max_khz, n, i;
	int ret;

	c = devm_kzalloc(dev, sizeof(*c), GFP_KERNEL);
	if (!c)
		return -ENOMEM;
	mutex_init(&c->lock);
	c->dev = dev;
	c->alias = VC_UNCACHED_ALIAS;

	c->mbox = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(c->mbox))
		return PTR_ERR(c->mbox);

	/* The kernel rejects a DMA mask narrower than its DMA zone (4 GiB here). */
	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		return dev_err_probe(dev, ret, "no 32-bit DMA mask\n");

	ret = rpi5_alloc_buffer(c);
	if (ret)
		return ret;
	ret = devm_add_action_or_reset(dev, rpi5_free_buffer, c);
	if (ret)
		return ret;

	rpi5 = c;

	ret = rpi5_clk_property(FW_GET_MIN_CLOCK_RATE, &min_hz);
	if (!ret)
		ret = rpi5_clk_property(FW_GET_MAX_CLOCK_RATE, &max_hz);
	if (ret) {
		rpi5 = NULL;
		return dev_err_probe(dev, ret, "cannot read the ARM clock range\n");
	}

	dev_info(dev, "firmware ARM clock range %u-%u Hz (buffer %pad, alias %#x)\n",
		 min_hz, max_hz, &c->bus, c->alias);

	min_khz = min_hz / 1000;
	max_khz = max_hz / 1000;
	if (floor_khz && floor_khz < min_khz)
		min_khz = floor_khz;
	if (!min_khz || max_khz < min_khz) {
		rpi5 = NULL;
		return dev_err_probe(dev, -EINVAL, "bad ARM clock range %u-%u Hz\n",
				     min_hz, max_hz);
	}

	/* Evenly spaced steps from the minimum, ending exactly at the maximum. */
	n = DIV_ROUND_UP(max_khz - min_khz, STEP_KHZ) + 1;
	c->table = devm_kcalloc(dev, n + 1, sizeof(*c->table), GFP_KERNEL);
	if (!c->table) {
		rpi5 = NULL;
		dev_err(dev, "cannot allocate %u table entries\n", n + 1);
		return -ENOMEM;
	}
	for (i = 0; i < n; i++)
		c->table[i].frequency = min(min_khz + i * STEP_KHZ, max_khz);
	c->table[n].frequency = CPUFREQ_TABLE_END;

	/*
	 * Frequency invariance scales against capacity_freq_ref, which only the
	 * devicetree and CPPC paths fill in. Left at zero under ACPI, every
	 * transition trips the WARN in topology_set_freq_scale() and the
	 * scheduler never learns the CPUs slowed down.
	 */
	for_each_possible_cpu(i)
		per_cpu(capacity_freq_ref, i) = max_khz;

	ret = cpufreq_register_driver(&rpi5_cpufreq_driver);
	if (ret) {
		rpi5 = NULL;
		return dev_err_probe(dev, ret, "cannot register the cpufreq driver\n");
	}

	platform_set_drvdata(pdev, c);
	dev_info(dev, "ARM clock %u-%u MHz in %u steps (buffer %pad, alias %#x)\n",
		 min_khz / 1000, max_khz / 1000, n, &c->bus, c->alias);
	return 0;
}

static void rpi5_cpufreq_remove(struct platform_device *pdev)
{
	cpufreq_unregister_driver(&rpi5_cpufreq_driver);
	rpi5 = NULL;
}

static const struct of_device_id rpi5_cpufreq_of_match[] = {
	{ .compatible = "raspberrypi,bcm2712-cpufreq" },
	{ }
};
MODULE_DEVICE_TABLE(of, rpi5_cpufreq_of_match);

static struct platform_driver rpi5_cpufreq_platform_driver = {
	.probe	= rpi5_cpufreq_probe,
	.remove	= rpi5_cpufreq_remove,
	.driver	= {
		.name		= "rpi5-cpufreq",
		.of_match_table	= rpi5_cpufreq_of_match,
	},
};
module_platform_driver(rpi5_cpufreq_platform_driver);

MODULE_DESCRIPTION("Raspberry Pi 5 cpufreq driver for ACPI boots");
MODULE_LICENSE("GPL");
