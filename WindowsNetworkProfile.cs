using System;
using System.Runtime.InteropServices;

namespace CampusNet
{
    public sealed class WindowsNetworkProfile
    {
        // Use the typed Windows SDK interfaces because IDispatch cannot marshal
        // GUID return values for these two methods in Windows PowerShell.
        [ComImport, Guid("DCB00005-570F-4A9B-8D69-199FDBA5723B"), InterfaceType(ComInterfaceType.InterfaceIsDual)]
        private interface INetworkConnection
        {
            INetwork GetNetwork();
            [return: MarshalAs(UnmanagedType.VariantBool)]
            bool GetIsConnectedToInternet();
            [return: MarshalAs(UnmanagedType.VariantBool)]
            bool GetIsConnected();
            int GetConnectivity();
            Guid GetConnectionId();
            Guid GetAdapterId();
        }

        [ComImport, Guid("DCB00002-570F-4A9B-8D69-199FDBA5723B"), InterfaceType(ComInterfaceType.InterfaceIsDual)]
        private interface INetwork
        {
            [return: MarshalAs(UnmanagedType.BStr)]
            string GetName();
            void SetName([MarshalAs(UnmanagedType.BStr)] string name);
            [return: MarshalAs(UnmanagedType.BStr)]
            string GetDescription();
            void SetDescription([MarshalAs(UnmanagedType.BStr)] string description);
            Guid GetNetworkId();
        }

        public Guid AdapterId { get; private set; }
        public Guid NetworkId { get; private set; }
        public string Name { get; private set; }

        public static WindowsNetworkProfile Read(object item)
        {
            var connection = (INetworkConnection)item;
            if (!connection.GetIsConnected())
            {
                return null;
            }

            var network = connection.GetNetwork();
            return new WindowsNetworkProfile
            {
                AdapterId = connection.GetAdapterId(),
                NetworkId = network.GetNetworkId(),
                Name = network.GetName()
            };
        }
    }
}
