# Hardware and device events

Open a device and scroll below **Device information** to **Hardware & events**. The read-only sections load on the same page. Use **Refresh inventory** to repeat the reads. In the offline demo, open Atlas and choose **Severity 8** to isolate the temperature event. All demo values are synthetic.

The inventory uses the existing direct or HTTPS relay connection. Approve the device or relay certificate and configure credentials first. Use matching app and relay versions for event log selectors. The app shows the transport and local refresh time. When you reopen a device, the app shows its last successful reading while it requests new data. If the request fails, the original timestamp and a warning stay visible. Select **Try again** to refresh.

The app keeps up to 32 snapshots in memory. Closing the app clears them. Removing a device or changing its credentials or certificate pin clears its snapshot. Saving relay settings clears the cache. The demo and live devices use separate entries.

## Reading the results

| Display | WS-Management source | Interpretation |
| --- | --- | --- |
| AMT firmware | CIM_SoftwareIdentity | VersionString for the AMT component, including the legacy firmware identity. Other software versions are ignored. |
| BIOS and CPU | CIM_BIOSElement and CIM_Processor | BIOS version and distinct processor names. |
| Memory | CIM_PhysicalMemory | Sum of reported module capacities in GiB. Missing capacity or an incomplete enumeration prevents a partial total. |
| Boot settings | AMT_BootSettingData | BIOSSetup, UseSOL and UseIDER are flags reported by the controller. They do not confirm a one-time override or permanent boot order. |
| Device events | AMT_MessageLog | One window of up to 32 records. When the controller reports the count, the request starts in the last 32 positions. Otherwise it starts at the first position. |

**Not reported** means the field was absent or ambiguous. **Unsupported** requires an explicit unsupported response. **Read failed** includes permissions, timeouts, incomplete pages and malformed replies. Permissions and firmware vary across AMT and Standard Manageability. Treat these as observed results for this connection. No firmware generation has been hardware-qualified by these fixtures.

Event timestamps use the controller clock in UTC. Unknown times sort last. Filter locally by numeric severity. Source, event type and offset retain the controller codes. Malformed records are skipped with a warning. See Intel’s [AMT_MessageLog reference](https://software.intel.com/sites/manageability/AMT_Implementation_and_Reference_Guide/HTMLDocuments/WS-Management_Class_Reference/AMT_MessageLog.htm). The device log is separate from the [operator power history](power.md).

## Administration boundaries

This view cannot clear logs, change boot settings or restart a machine. Before enabling a boot override, record the existing settings, check capabilities, privileges and local consent, distinguish the next boot from a permanent change, and verify the setting and recovery after restart on a test machine.

[Configuration work](https://github.com/nlistgarten/amt_manager/issues/23) also requires a recovery path for DNS or network loss, a second working administrator before account changes, and device certificate recovery independent of local trust pins. Record provisioning mode, policy restrictions and firmware in each test. Leave unsupported settings unchanged.
