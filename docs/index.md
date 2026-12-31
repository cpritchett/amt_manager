<img src="images/mark.svg" alt="" width="62">

# AMT Manager

Manage a PC from your desktop or phone, even when the remote operating system won’t start. Try the offline demo on one laptop without special hardware.

[Try the demo](demo.md) · [Connect a device](homelab.md) · [Set up a relay](relay.md)

![Sample inventory comparing management profiles, KVM availability and controller status](images/inventory.png)

## How AMT fits into vPro

Imagine your home server stops responding after a reboot. **Intel® Active Management Technology (AMT)** runs in the machine’s firmware, independently of the operating system. Once you configure AMT, you can check whether the machine is on as long as it has standby power and network access. On supported systems, the remote keyboard, video and mouse (KVM) console can even show you where startup stalled.

**Intel vPro®** is Intel’s broader platform for business PCs. Some vPro systems include AMT. Others offer Intel® Standard Manageability, which lacks remote KVM. Check the manufacturer’s specifications for your exact model and configuration. Only the machine you want to manage needs AMT.

Intel’s [vPro overview](https://www.intel.com/content/www/us/en/architecture-and-technology/vpro/what-is-vpro.html) explains the platform. See the [management feature comparison](https://www.intel.com/content/www/us/en/support/articles/000090499/technologies/intel-active-management-technology-intel-amt.html) to check capabilities or the [AMT setup guide](https://www.intel.com/content/www/us/en/developer/articles/guide/getting-started-with-active-management-technology.html) to get started.

## Choose your connection

| I want to… | Start with |
| --- | --- |
| Try the controls without contacting a device | [Interactive demo](demo.md) |
| Find out which features work on real devices and in the demo | [Feature support matrix](support.md) |
| Read hardware and event logs for several machines | [Group checks](homelab.md#check-a-group) |
| Manage a machine on my own network | [Direct connection](homelab.md) |
| Reach a management VLAN from a phone | [HTTPS relay](relay.md) |
| Check a machine after a lost reply | [Power recovery](power.md) |
| Test WS-MAN reads without firmware | [Loopback simulator](simulator.md) |

Console protocols and power changes remain experimental. Check the [roadmap](roadmap.md) for validation work.

---

AMT Manager is an independent project. Intel does not sponsor or endorse it. Intel and Intel vPro are trademarks of Intel Corporation or its subsidiaries. All other trademarks belong to their respective owners.
